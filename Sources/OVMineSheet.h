/* "From a long recording" (2.1): choose an interview or a podcast, let the engine find where this voice speaks and pick
   a 6–14 s sample per mood by intonation (worker mine_moods, cns_moods.py), listen to the candidates, keep the ones
   that sound right. Kept moods are copied into the voice and cloned (OVCloneMood). */
#import <Cocoa/Cocoa.h>
#import "OVStore.h"

NS_ASSUME_NONNULL_BEGIN

@interface OVMineSheet : NSObject
/// Asks for the file, runs the analysis in a sheet on `window` and saves what is kept into `voice`.
/// `mainSample` is called with the neutral clip when "Also make it the voice's main sample" is on (a voice without a
/// sample has it on by default); `finished` after the sheet closes, with YES when anything was saved.
+ (void)runForVoice:(OVVoice *)voice window:(NSWindow *)window
         mainSample:(void (^_Nullable)(NSString *path))mainSample
           finished:(void (^_Nullable)(BOOL saved))finished;
@end

NS_ASSUME_NONNULL_END
