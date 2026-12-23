#import <AudioToolbox/AudioToolbox.h>

NS_ASSUME_NONNULL_BEGIN

/// Saved with the Audio Hijack session. Never renumber these.
typedef NS_ENUM(AUParameterAddress, MuteBlockSetting) {
    /// Stay silent, rather than pass audio through, when the app isn't running.
    MuteBlockSettingSilentWithoutApp = 0,
    /// Turn the audio down when muted, rather than silence it.
    MuteBlockSettingLowersWhenMuted = 1,
    /// How far to turn it down, in decibels.
    MuteBlockSettingLoweredLevel = 2,
};

typedef NS_ENUM(NSInteger, MuteBlockAppState) {
    MuteBlockAppStateNotRunning,
    MuteBlockAppStateLive,
    MuteBlockAppStateMuted,
};

/// Passes audio through, or silences it while the app is muted.
@interface MuteBlock : AUAudioUnit
@property (nonatomic, readonly) MuteBlockAppState appState;
/// Asks the app to mute or unmute, exactly as its shortcut would.
- (void)requestMuted:(BOOL)muted;
@end

NS_ASSUME_NONNULL_END
