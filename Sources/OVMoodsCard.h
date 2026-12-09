/* The "Moods" card of a voice (2.1): one sample per mood, recorded or chosen, each cloned into its own voice profile.
   The Speech page speaks from a mood's own sample when the voice has one (OVVoice workerSpecForMood:). */
#import <Cocoa/Cocoa.h>
#import "OVStore.h"

NS_ASSUME_NONNULL_BEGIN

/// Makes the voice profile of one mood sample (the worker's clone command; Whisper writes its text). On success the
/// voice's `moods` entry gets the text and length and is saved. A long file is cut to its best 6–14 s by the clone.
void OVCloneMood(OVVoice *voice, NSString *mood, void (^_Nullable status)(NSString *msg), void (^done)(NSString *_Nullable error));

/// SF Symbol of a mood id (the same as the Speech page's mood picker).
NSString *OVMoodSymbol(NSString *mood);

@interface OVMoodsCard : NSObject
@property (readonly) NSView *view;
@property (nullable, nonatomic) OVVoice *voice;
/// "From a long recording…" in the card header.
@property (copy, nullable) void (^onMine)(void);
/// A line for the page's status label.
@property (copy, nullable) void (^onStatus)(NSString *msg);
- (void)refresh;
/// Stops a recording in progress (another voice was opened).
- (void)stopRecording;
@end

NS_ASSUME_NONNULL_END
