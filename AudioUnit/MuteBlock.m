// The Audio Unit that Audio Hijack loads as the Mute//Check block.
// It passes audio through, or silence while the app is running and says the mic is muted.
// Objective-C because the render block must not allocate, lock or call the Swift runtime.

#import <AudioToolbox/AudioToolbox.h>
#import <AVFAudio/AVFAudio.h>
#import <math.h>
#import <errno.h>
#import <notify.h>
#import <signal.h>
#import <stdatomic.h>
#import <time.h>

// Keep these names in step with MuteSignal.swift.
#ifndef MUTE_SIGNAL_PREFIX
#define MUTE_SIGNAL_PREFIX "com.ciretose.app.mutecheck"
#endif
static const char *const kMutedName = MUTE_SIGNAL_PREFIX ".muted";
static const char *const kBlockName = MUTE_SIGNAL_PREFIX ".block";

static const double kFadeSeconds = 0.01;

typedef struct {
    atomic_bool muted;
    atomic_bool bypassed;
    atomic_bool silent;      // The last render ended fully silent.
    atomic_uint renderCount;
    float gain;              // Render thread only, once rendering.
    float gainStep;
    const AudioBufferList *scratch;  // Used when the host provides no output buffers.
    AUAudioFrameCount maxFrames;
} RenderState;

/// The app's process ID, shifted left one bit, with the low bit set if muted.
/// Checking the process means that a crash can't leave the block silent.
static bool isMutedByRunningApp(int token) {
    uint64_t request = 0;
    if (notify_get_state(token, &request) != NOTIFY_STATUS_OK || !(request & 1)) return false;
    // Signal 0 only checks. The sandbox refuses it for a running process, which is an answer too.
    return kill((pid_t)(request >> 1), 0) == 0 || errno != ESRCH;
}

@interface MuteBlock : AUAudioUnit
@end

@implementation MuteBlock {
    RenderState *_state;
    AUAudioUnitBus *_inputBus;
    AUAudioUnitBus *_outputBus;
    AUAudioUnitBusArray *_inputBusses;
    AUAudioUnitBusArray *_outputBusses;
    AVAudioPCMBuffer *_buffer;
    dispatch_queue_t _queue;
    dispatch_source_t _reportTimer;
    int _mutedToken;
    int _blockToken;
}

- (instancetype)initWithComponentDescription:(AudioComponentDescription)description
                                     options:(AudioComponentInstantiationOptions)options
                                       error:(NSError **)outError {
    self = [super initWithComponentDescription:description options:options error:outError];
    if (!self) return nil;

    _state = calloc(1, sizeof(RenderState));
    _mutedToken = _blockToken = NOTIFY_TOKEN_INVALID;
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    _inputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    if (!_inputBus || !_outputBus) return nil;
    _inputBusses = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput busses:@[_inputBus]];
    _outputBusses = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeOutput busses:@[_outputBus]];

    _queue = dispatch_queue_create("com.ciretose.app.mutecheck.block", DISPATCH_QUEUE_SERIAL);
    RenderState *state = _state;
    notify_register_dispatch(kMutedName, &_mutedToken, _queue, ^(int token) {
        atomic_store(&state->muted, isMutedByRunningApp(token));
    });
    // The app may have muted before this block was loaded.
    atomic_store(&_state->muted, isMutedByRunningApp(_mutedToken));

    notify_register_check(kBlockName, &_blockToken);
    [self startReporting];
    return self;
}

- (void)dealloc {
    if (_mutedToken != NOTIFY_TOKEN_INVALID) notify_cancel(_mutedToken);
    if (_blockToken != NOTIFY_TOKEN_INVALID) notify_cancel(_blockToken);
    if (_reportTimer) dispatch_source_cancel(_reportTimer);
    RenderState *state = _state;
    // Freed on the queue, after any handler that is still using it.
    if (_queue) dispatch_async(_queue, ^{ free(state); });
    else free(state);
}

/// Tells the app when this block last ran and whether it was silent: milliseconds of uptime,
/// shifted left one bit, with the low bit set if silent. Zero once audio stops.
/// Posts only when something changed; the time is there in case this process dies.
- (void)startReporting {
    RenderState *state = _state;
    int token = _blockToken, mutedToken = _mutedToken;
    __block unsigned lastCount = 0;
    __block int idleTicks = 0;
    __block bool running = false, wasSilent = false;
    _reportTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_reportTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 20, NSEC_PER_SEC / 100);
    dispatch_source_set_event_handler(_reportTimer, ^{
        // Nothing announces the app quitting, so look for it here.
        if (atomic_load(&state->muted)) atomic_store(&state->muted, isMutedByRunningApp(mutedToken));

        unsigned count = atomic_load(&state->renderCount);
        if (count == lastCount) {
            // Large buffers can leave a few ticks between renders.
            if (!running || ++idleTicks < 6) return;
            running = false;
            notify_set_state(token, 0);
            notify_post(kBlockName);
            return;
        }
        lastCount = count;
        idleTicks = 0;
        bool silent = atomic_load(&state->silent);
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / NSEC_PER_MSEC;
        notify_set_state(token, now << 1 | (silent ? 1 : 0));
        if (!running || silent != wasSilent) notify_post(kBlockName);
        running = true;
        wasSilent = silent;
    });
    dispatch_resume(_reportTimer);
}

- (AUAudioUnitBusArray *)inputBusses { return _inputBusses; }
- (AUAudioUnitBusArray *)outputBusses { return _outputBusses; }

/// Any number of channels, as long as in and out match.
- (NSArray<NSNumber *> *)channelCapabilities { return @[@-1, @-1]; }
- (BOOL)canProcessInPlace { return YES; }

- (BOOL)shouldBypassEffect { return atomic_load(&_state->bypassed); }
- (void)setShouldBypassEffect:(BOOL)bypass { atomic_store(&_state->bypassed, bypass); }

- (BOOL)allocateRenderResourcesAndReturnError:(NSError **)outError {
    if (![super allocateRenderResourcesAndReturnError:outError]) return NO;
    if (_inputBus.format.channelCount != _outputBus.format.channelCount) {
        if (outError) *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:kAudioUnitErr_FormatNotSupported userInfo:nil];
        [super deallocateRenderResources];
        return NO;
    }
    _buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_inputBus.format frameCapacity:self.maximumFramesToRender];
    _buffer.frameLength = self.maximumFramesToRender;
    _state->scratch = _buffer.audioBufferList;
    _state->maxFrames = self.maximumFramesToRender;
    _state->gainStep = (float)(1.0 / (kFadeSeconds * _outputBus.format.sampleRate));
    // Start where we mean to be, so that starting muted never lets a fade's worth through.
    _state->gain = atomic_load(&_state->muted) && !atomic_load(&_state->bypassed) ? 0 : 1;
    return YES;
}

- (void)deallocateRenderResources {
    [super deallocateRenderResources];
    _state->scratch = NULL;
    _buffer = nil;
}

- (AUInternalRenderBlock)internalRenderBlock {
    RenderState *state = _state;
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp,
                              AUAudioFrameCount frames, NSInteger bus, AudioBufferList *output,
                              const AURenderEvent *events, AURenderPullInputBlock pullInput) {
        if (!pullInput) return kAudioUnitErr_NoConnection;
        if (!state->scratch) return kAudioUnitErr_Uninitialized;
        if (frames > state->maxFrames) return kAudioUnitErr_TooManyFramesToProcess;

        for (UInt32 i = 0; i < output->mNumberBuffers && i < state->scratch->mNumberBuffers; i++) {
            if (!output->mBuffers[i].mData) output->mBuffers[i].mData = state->scratch->mBuffers[i].mData;
            output->mBuffers[i].mDataByteSize = frames * sizeof(float) * output->mBuffers[i].mNumberChannels;
        }
        AudioUnitRenderActionFlags pullFlags = 0;
        AUAudioUnitStatus status = pullInput(&pullFlags, timestamp, frames, 0, output);
        if (status != noErr) return status;

        bool mute = atomic_load_explicit(&state->muted, memory_order_relaxed)
            && !atomic_load_explicit(&state->bypassed, memory_order_relaxed);
        float target = mute ? 0 : 1;
        float start = state->gain, end = start;
        if (start != 1 || target != 1) {
            for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
                float *samples = output->mBuffers[i].mData;
                UInt32 channels = output->mBuffers[i].mNumberChannels;
                float gain = start;
                for (AUAudioFrameCount frame = 0; frame < frames; frame++) {
                    gain = target > gain ? fminf(target, gain + state->gainStep) : fmaxf(target, gain - state->gainStep);
                    for (UInt32 c = 0; c < channels; c++) samples[frame * channels + c] *= gain;
                }
                end = gain;
            }
        }
        state->gain = end;
        atomic_store_explicit(&state->silent, end == 0, memory_order_relaxed);
        atomic_fetch_add_explicit(&state->renderCount, 1, memory_order_relaxed);
        return noErr;
    };
}

@end

@interface MuteBlockFactory : NSObject <AUAudioUnitFactory>
@end

@implementation MuteBlockFactory
- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {}
- (AUAudioUnit *)createAudioUnitWithComponentDescription:(AudioComponentDescription)description error:(NSError **)error {
    return [[MuteBlock alloc] initWithComponentDescription:description options:0 error:error];
}
@end
