#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const OVVoicesDidChangeNotification;
extern NSNotificationName const OVHistoryDidChangeNotification;

@class OVJob;

#pragma mark - Voices

/// A cloned voice: folder with meta.plist, reference.wav and prompt.pt.
@interface OVVoice : NSObject
@property (copy) NSString *identifier, *folder, *name, *refText;
@property (nullable, copy) NSString *language;   // language spoken in the sample (e.g. "uk"); nil = unknown
@property BOOL languageAuto;                      // the language is detected from the sample, not picked by hand
@property BOOL accented;                          // the sample has a noticeable accent: its own language is adapted too
@property (copy) NSDate *created;
@property double seconds;
@property (readonly) NSString *referencePath, *promptPath;
@property (readonly) BOOL ready;
/// {prompt, audio, ref_text} for the worker (it re-encodes the sample if the prompt is missing).
@property (readonly) NSDictionary *workerSpec;
/// Same, for speech in `language`: when it differs from the sample's language (and accent removal is on),
/// the worker is told where to keep the prompt it adapts to that language.
- (NSDictionary *)workerSpecForLanguage:(nullable NSString *)language;
/// Whether speech in `language` goes through accent removal (another language than the sample's, or an accented sample).
- (BOOL)adaptsToLanguage:(nullable NSString *)language;
/// Languages this voice has already learned to pronounce (adapted-<code>.npz in its folder).
@property (readonly) NSArray<NSString *> *adaptedLanguages;
- (NSString *)adaptedSamplePath:(NSString *)language;
- (void)forgetAdaptations;
/// Pronunciation training in `language` (adapted-<lang>.json): "original" and "trained" {pronunciation, likeness}
/// and the rounds; nil when it was never checked.
- (nullable NSDictionary *)trainingInfo:(NSString *)language;
- (NSString *)trainingBase:(NSString *)language;   // adapted-<lang> without an extension
/// Makes round `round` of the last training the voice's sample for `language` (picked by ear).
- (BOOL)useTrainingRound:(NSInteger)round language:(NSString *)language;
/// Back to the original sample in `language`.
- (void)forgetTraining:(NSString *)language;
/// Mood samples (2.1): moods/<mood>.wav is the voice speaking in that mood, moods/<mood>.npz its voice profile; the
/// moods are the ids of +[OVSettings moods]. `moods` keeps {refText, seconds} per mood (meta.plist "moods").
@property (copy) NSDictionary<NSString *, NSDictionary *> *moods;
- (NSString *)moodReferencePath:(NSString *)mood;
- (NSString *)moodPromptPath:(NSString *)mood;
- (BOOL)hasMood:(NSString *)mood;                 // a sample is there
- (BOOL)moodReady:(NSString *)mood;               // and its voice profile is made
/// {prompt, audio, ref_text} of the mood's sample for the worker; nil when the voice has no usable sample for it.
- (nullable NSDictionary *)workerSpecForMood:(nullable NSString *)mood;
/// Copies `path` in as the mood's sample (the old profile goes; it is made again by a clone); YES when copied.
- (BOOL)setMoodSample:(NSString *)path mood:(NSString *)mood;
- (void)removeMood:(NSString *)mood;
- (void)save;
@end

@interface OVVoices : NSObject
+ (instancetype)shared;
@property (readonly) NSArray<OVVoice *> *all;
- (void)reload;
- (OVVoice *)createNamed:(NSString *)name;
- (void)remove:(OVVoice *)v;
- (nullable OVVoice *)voiceWithId:(NSString *)identifier;
@end

#pragma mark - Generations

@interface OVGeneration : NSObject
@property (copy) NSString *path, *text, *voiceName;
@property (nullable, copy) NSString *voiceId;
@property (copy) NSDate *date;
@property double seconds, elapsed;
@property double clarity;                       // 0…1 from auto-improve, <0 = not measured
@property double likeness;                      // 0…1 voice likeness to the sample (ECAPA), <0 = not measured
@property (copy) NSArray<NSDictionary *> *problems;  // phrases that stayed unclear
/// The master `path` is always a WAV. `originalPath`: the dry (before the effects chain) WAV next to it, nil when no chain ran.
/// `exportedPath`: the copy in `formatId` next to the master (nil for WAV). `formatId` is an OVExport identifier ("wav" for old entries).
@property (nullable, copy) NSString *originalPath, *exportedPath;
@property (nonatomic, copy) NSString *formatId;
/// What Reveal and drag hand out: the exported copy when there is one, else the master.
@property (readonly) NSString *deliveryPath;
@end

@interface OVHistory : NSObject
+ (instancetype)shared;
@property (readonly) NSArray<OVGeneration *> *all;
- (void)reload;
- (NSString *)newOutputPathForText:(NSString *)text;
/// `result` keys beyond the worker's: "dry_path" (the .dry.wav of a chain run), "exported_path" + "format" (the copy in the chosen format).
- (void)record:(NSString *)path text:(NSString *)text voice:(nullable OVVoice *)voice result:(NSDictionary *)result;
- (void)remove:(OVGeneration *)g;
/// The history entry of a finished synth job: its text, voice (request[@"_voiceId"]) and result.
- (void)recordJob:(OVJob *)job;
/// Adds the copy in another format to the entry of `path` (the WAV master) and reloads.
- (void)attachExport:(NSString *)exported format:(NSString *)formatId toPath:(NSString *)path;
@end

#pragma mark - Synth request helpers

/// "<name>.wav" -> "<name>.dry.wav": where the unprocessed take goes when an effects chain runs.
NSString *OVDryPathForOutput(NSString *out);
/// Adds "chain" and "dry_out" to a synth request when `chain` has entries; leaves the request untouched when it is empty or nil.
void OVSynthApplyChain(NSMutableDictionary *req, NSArray<NSDictionary *> *_Nullable chain, NSString *out);

#pragma mark - Audio helpers

/// Converts any audio file AVFoundation can read into 24 kHz mono 16-bit WAV.
BOOL OVConvertToWav(NSString *src, NSString *dst, double *_Nullable seconds, NSError **error);
double OVAudioDuration(NSString *path);

#pragma mark - Settings

@interface OVSettings : NSObject
+ (void)registerDefaults;
/// Model spec sent to the worker (path, lora, bits).
+ (nullable NSDictionary *)modelSpec;
/// Generation params sent with synth (expert values from Settings + the voice style of the Speech page).
+ (NSDictionary *)generationParams;
/// Voice style presets: @[@{@"id", @"emoji", @"title", values…}], the first one is neutral.
+ (NSArray<NSDictionary *> *)moods;
+ (void)applyMood:(NSString *)identifier;
/// Whether any style control is away from neutral.
+ (BOOL)styleIsNeutral;
/// Remove the accent of the sample's language when speaking another one.
+ (BOOL)adaptAccent;
+ (NSString *)language; // a language code or "auto"
/// Auto-improve options sent with synth (asr path is added by the caller).
+ (NSDictionary *)improveParams;
+ (double)physicalMemoryGB;
/// Precision for the voice model / Whisper right now (fixed in settings or chosen from free memory).
+ (NSInteger)ttsBits;
+ (NSInteger)asrBits;
/// Keep only one model in memory at a time and drop Whisper right after use (default on ≤12 GB Macs).
+ (BOOL)lowMemory;
/// Export format of new recordings (an OVExport identifier, default "wav") and its quality (negative = the format's default).
+ (NSString *)exportFormatId;
+ (NSInteger)exportQuality;
/// The six style values of generationParams[@"style"] (intonation, energy, pitch, tone, pauses, volume).
+ (NSDictionary *)currentStyle;
/// Writes the style values a preset carries to the settings (keys it lacks stay), and marks the mood as custom.
+ (void)applyStyle:(NSDictionary *)style;
@end

NS_ASSUME_NONNULL_END
