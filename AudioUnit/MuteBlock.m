// The Audio Unit that Audio Hijack loads as the Mute//Check block.
// It passes audio through, or silences it (or turns it down) while the app says the mic is muted.
// Objective-C because the render block must not allocate, lock or call the Swift runtime.

#import "MuteBlock.h"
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
static const char *const kLoweredName = MUTE_SIGNAL_PREFIX ".lowered";
static const char *const kRequestMuteName = MUTE_SIGNAL_PREFIX ".requestMute";
static const char *const kRequestUnmuteName = MUTE_SIGNAL_PREFIX ".requestUnmute";

static const double kFadeSeconds = 0.01;

typedef struct {
    atomic_bool silentWithoutApp;
    atomic_bool lowersWhenMuted;
    _Atomic float loweredLevel;
    _Atomic float target;    // The gain to fade to: 1 when live.
    atomic_bool bypassed;
    atomic_bool settled;     // The last render ended at the muted gain.
    atomic_uint renderCount;
    float gain;              // Render thread only, once rendering.
    float gainStep;
    const AudioBufferList *scratch;  // Used when the host provides no output buffers.
    AUAudioFrameCount maxFrames;
} RenderState;

/// The app sends its process ID, shifted left one bit, with the low bit set if muted.
/// Checking the process means that a crash can't leave the block muted.
static MuteBlockAppState readAppState(int token) {
    uint64_t request = 0;
    if (notify_get_state(token, &request) != NOTIFY_STATUS_OK || request >> 1 == 0) return MuteBlockAppStateNotRunning;
    // Signal 0 only checks. The sandbox refuses it for a running process, which is an answer too.
    if (kill((pid_t)(request >> 1), 0) != 0 && errno == ESRCH) return MuteBlockAppStateNotRunning;
    return request & 1 ? MuteBlockAppStateMuted : MuteBlockAppStateLive;
}

static void updateTarget(RenderState *state, int token) {
    MuteBlockAppState app = readAppState(token);
    float target = 1;
    if (app == MuteBlockAppStateMuted) {
        target = atomic_load(&state->lowersWhenMuted) ? powf(10, atomic_load(&state->loweredLevel) / 20) : 0;
    } else if (app == MuteBlockAppStateNotRunning && atomic_load(&state->silentWithoutApp)) {
        target = 0;
    }
    atomic_store(&state->target, target);
}

@implementation MuteBlock {
    RenderState *_state;
    AUAudioUnitBus *_inputBus;
    AUAudioUnitBus *_outputBus;
    AUAudioUnitBusArray *_inputBusses;
    AUAudioUnitBusArray *_outputBusses;
    AVAudioPCMBuffer *_buffer;
    dispatch_queue_t _queue;
    dispatch_source_t _reportTimer;
    AUParameterTree *_parameterTree;
    int _mutedToken;
    int _blockToken;
    int _loweredToken;
}

- (instancetype)initWithComponentDescription:(AudioComponentDescription)description
                                     options:(AudioComponentInstantiationOptions)options
                                       error:(NSError **)outError {
    self = [super initWithComponentDescription:description options:options error:outError];
    if (!self) return nil;

    _state = calloc(1, sizeof(RenderState));
    atomic_store(&_state->loweredLevel, -20);
    _mutedToken = _blockToken = _loweredToken = NOTIFY_TOKEN_INVALID;
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    _inputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    if (!_inputBus || !_outputBus) return nil;
    _inputBusses = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput busses:@[_inputBus]];
    _outputBusses = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeOutput busses:@[_outputBus]];

    _queue = dispatch_queue_create("com.ciretose.app.mutecheck.block", DISPATCH_QUEUE_SERIAL);
    RenderState *state = _state;
    notify_register_dispatch(kMutedName, &_mutedToken, _queue, ^(int token) {
        updateTarget(state, token);
    });
    // The app may have muted before this block was loaded.
    updateTarget(_state, _mutedToken);
    [self createParameters];

    notify_register_check(kBlockName, &_blockToken);
    notify_register_check(kLoweredName, &_loweredToken);
    [self startReporting];
    return self;
}

- (void)dealloc {
    if (_mutedToken != NOTIFY_TOKEN_INVALID) notify_cancel(_mutedToken);
    if (_blockToken != NOTIFY_TOKEN_INVALID) notify_cancel(_blockToken);
    if (_loweredToken != NOTIFY_TOKEN_INVALID) notify_cancel(_loweredToken);
    if (_reportTimer) dispatch_source_cancel(_reportTimer);
    RenderState *state = _state;
    // Freed on the queue, after any handler that is still using it.
    if (_queue) dispatch_async(_queue, ^{ free(state); });
    else free(state);
}

- (void)createParameters {
    AudioUnitParameterOptions options = kAudioUnitParameterFlag_IsReadable | kAudioUnitParameterFlag_IsWritable;
    AUParameter *silentWithoutApp = [AUParameterTree createParameterWithIdentifier:@"silentWithoutApp"
        name:@"Stay silent if Mute//Check isn't running" address:MuteBlockSettingSilentWithoutApp
        min:0 max:1 unit:kAudioUnitParameterUnit_Boolean unitName:nil flags:options valueStrings:nil dependentParameters:nil];
    AUParameter *lowers = [AUParameterTree createParameterWithIdentifier:@"lowersWhenMuted"
        name:@"Turn down instead of silencing" address:MuteBlockSettingLowersWhenMuted
        min:0 max:1 unit:kAudioUnitParameterUnit_Boolean unitName:nil flags:options valueStrings:nil dependentParameters:nil];
    AUParameter *level = [AUParameterTree createParameterWithIdentifier:@"loweredLevel"
        name:@"Turned-down level" address:MuteBlockSettingLoweredLevel
        min:-40 max:-6 unit:kAudioUnitParameterUnit_Decibels unitName:nil flags:options valueStrings:nil dependentParameters:nil];
    level.value = atomic_load(&_state->loweredLevel);
    _parameterTree = [AUParameterTree createTreeWithChildren:@[silentWithoutApp, lowers, level]];

    __weak MuteBlock *weakSelf = self;
    _parameterTree.implementorValueObserver = ^(AUParameter *parameter, AUValue value) {
        MuteBlock *block = weakSelf;
        if (!block) return;
        RenderState *state = block->_state;
        switch ((MuteBlockSetting)parameter.address) {
            case MuteBlockSettingSilentWithoutApp: atomic_store(&state->silentWithoutApp, value >= 0.5f); break;
            case MuteBlockSettingLowersWhenMuted: atomic_store(&state->lowersWhenMuted, value >= 0.5f); break;
            case MuteBlockSettingLoweredLevel: atomic_store(&state->loweredLevel, fminf(-6, fmaxf(-40, value))); break;
        }
        // The report timer applies it.
    };
    _parameterTree.implementorValueProvider = ^AUValue(AUParameter *parameter) {
        MuteBlock *block = weakSelf;
        if (!block) return 0;
        RenderState *state = block->_state;
        switch ((MuteBlockSetting)parameter.address) {
            case MuteBlockSettingSilentWithoutApp: return atomic_load(&state->silentWithoutApp);
            case MuteBlockSettingLowersWhenMuted: return atomic_load(&state->lowersWhenMuted);
            case MuteBlockSettingLoweredLevel: return atomic_load(&state->loweredLevel);
        }
        return 0;
    };
}

- (AUParameterTree *)parameterTree { return _parameterTree; }

- (MuteBlockAppState)appState { return readAppState(_mutedToken); }

- (void)requestMuted:(BOOL)muted {
    notify_post(muted ? kRequestMuteName : kRequestUnmuteName);
}

/// Tells the app when this block last ran and whether it was muted: milliseconds of uptime,
/// shifted left one bit, with the low bit set if muted. Zero once audio stops.
/// Blocks that only turn the audio down report under another name, so the app never calls that silent.
/// Posts only when something changed; the time is there in case this process dies.
- (void)startReporting {
    RenderState *state = _state;
    int blockToken = _blockToken, loweredToken = _loweredToken, mutedToken = _mutedToken;
    __block unsigned lastCount = 0;
    __block int idleTicks = 0;
    __block bool running = false, wasSettled = false, wasLowering = false;
    __block uint64_t lastReport = 0;
    void (^clear)(bool) = ^(bool lowering) {
        // Leave the report of any other block that is still running.
        int token = lowering ? loweredToken : blockToken;
        uint64_t current = 0;
        if (notify_get_state(token, &current) == NOTIFY_STATUS_OK && current == lastReport) notify_set_state(token, 0);
        notify_post(lowering ? kLoweredName : kBlockName);
    };
    _reportTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_reportTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 20, NSEC_PER_SEC / 100);
    dispatch_source_set_event_handler(_reportTimer, ^{
        // Applies changed settings, and notices the app quitting, which nothing announces.
        updateTarget(state, mutedToken);

        unsigned count = atomic_load(&state->renderCount);
        if (count == lastCount) {
            // Large buffers can leave a few ticks between renders.
            if (!running || ++idleTicks < 6) return;
            running = false;
            clear(wasLowering);
            return;
        }
        lastCount = count;
        idleTicks = 0;
        bool settled = atomic_load(&state->settled), lowering = atomic_load(&state->lowersWhenMuted);
        if (running && lowering != wasLowering) {
            clear(wasLowering);
            running = false;
        }
        lastReport = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / NSEC_PER_MSEC << 1 | (settled ? 1 : 0);
        notify_set_state(lowering ? loweredToken : blockToken, lastReport);
        if (!running || settled != wasSettled) notify_post(lowering ? kLoweredName : kBlockName);
        running = true;
        wasSettled = settled;
        wasLowering = lowering;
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
    updateTarget(_state, _mutedToken);
    _state->gain = atomic_load(&_state->bypassed) ? 1 : atomic_load(&_state->target);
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

        float target = atomic_load_explicit(&state->bypassed, memory_order_relaxed)
            ? 1 : atomic_load_explicit(&state->target, memory_order_relaxed);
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
        atomic_store_explicit(&state->settled, target < 1 && end == target, memory_order_relaxed);
        atomic_fetch_add_explicit(&state->renderCount, 1, memory_order_relaxed);
        return noErr;
    };
}

@end
