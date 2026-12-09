#import "OVMoodsCard.h"
#import "OVPages.h"
#import "OVUI.h"
#import "OVDesign.h"
#import "OVLocale.h"
#import "OVModels.h"
#import "OVWorker.h"
#import "OVPaths.h"
#import "OVTrim.h"
#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSString *OVMoodSymbol(NSString *mood) {
    static NSDictionary *symbols;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        symbols = @{@"neutral": @"face.dashed", @"calm": @"leaf", @"cheerful": @"sun.max", @"energetic": @"bolt",
                    @"serious": @"eyeglasses", @"warm": @"heart", @"sad": @"cloud.rain", @"storyteller": @"book"};
    });
    return symbols[mood] ?: @"circle";
}

void OVCloneMood(OVVoice *voice, NSString *mood, void (^status)(NSString *), void (^done)(NSString *)) {
    NSDictionary *spec = [OVSettings modelSpec];
    if (!spec) { done(L(@"Finish setup first: the OmniVoice engine and model.")); return; }
    OVModel *asr = [OVModels shared].asrModel;
    NSString *text = voice.moods[mood][@"refText"] ?: @"";
    if (!asr && !text.length) { done(L(@"Download Whisper on the Models page: it writes down what each mood sample says.")); return; }
    NSString *audio = [voice moodReferencePath:mood], *vid = voice.identifier;
    NSMutableDictionary *req = [@{@"cmd": @"clone", @"model": spec, @"audio": audio, @"ref_text": text,
                                  @"out": [voice moodPromptPath:mood], @"language": voice.language ?: @"auto"} mutableCopy];
    if (asr) req[@"asr_path"] = asr.localPath;
    [[OVWorker shared] request:req status:status progress:nil done:^(NSDictionary *data, NSString *error) {
        if (error) { done(error); return; }
        OVVoice *v = [[OVVoices shared] voiceWithId:vid];
        if (!v) { done(nil); return; }
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *trimmed = data[@"trimmed"];
        if (trimmed.length && [fm fileExistsAtPath:trimmed]) {   // a long file: the clone used its best seconds, they are the sample now
            [fm removeItemAtPath:audio error:nil];
            [fm moveItemAtPath:trimmed toPath:audio error:nil];
        }
        NSMutableDictionary *m = [v.moods mutableCopy] ?: [NSMutableDictionary dictionary];
        m[mood] = @{@"refText": data[@"ref_text"] ?: text, @"seconds": @([data[@"seconds"] doubleValue] ?: OVAudioDuration(audio))};
        v.moods = m;
        [v save];
        done(nil);
    }];
}

static NSTimeInterval MoodRecordLimit(void) {
    double v = [[NSUserDefaults.standardUserDefaults stringForKey:@"recordLimit"] doubleValue];
    return v >= 5 ? v : 60;
}

#pragma mark - Card

@interface OVMoodRow : NSObject
@property (copy) NSString *mood;
@property NSTextField *state;
@property NSButton *record, *choose, *play, *remove;
@end
@implementation OVMoodRow
@end

@interface OVMoodsCard () <AVAudioRecorderDelegate>
@property (readwrite) NSView *view;
@property NSMutableArray<OVMoodRow *> *rows;
@property NSMutableSet<NSString *> *cloning;
@property NSMutableDictionary<NSString *, NSString *> *errors;
@property (nullable) AVAudioRecorder *recorder;
@property (nullable, copy) NSString *recordingMood, *recordingVoiceId;
@property NSTimeInterval recordingLimit;
@property (nullable) NSTimer *timer;
@property NSButton *mineButton;
@end

@implementation OVMoodsCard

- (instancetype)init {
    if (!(self = [super init])) return nil;
    self.rows = [NSMutableArray array];
    self.cloning = [NSMutableSet set];
    self.errors = [NSMutableDictionary dictionary];
    NSMutableArray *lines = [NSMutableArray array];
    NSTextField *hint = OVWrapLabel(L(@"A cloned voice takes its feeling from its sample. Record a sample for each mood you need: on the Speech page, that mood is spoken from it."), 13, OVColor(OVRoleMuted));
    [lines addObject:hint];
    for (NSDictionary *m in [OVSettings moods]) {
        OVMoodRow *r = [OVMoodRow new];
        r.mood = m[@"id"];
        NSImageView *icon = OVSymbol(OVMoodSymbol(r.mood), 15, OVColor(OVRoleMuted));
        NSTextField *title = OVLabel(m[@"title"], 14, NSFontWeightSemibold, nil);
        [title.widthAnchor constraintEqualToConstant:112].active = YES;
        r.state = OVLabel(@"", 13, NSFontWeightRegular, OVColor(OVRoleMuted));
        r.state.lineBreakMode = NSLineBreakByTruncatingTail;
        [r.state setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [r.state setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];   // takes the room between the play button and the actions
        r.play = OVPlayButton(self, @selector(play:));
        r.play.accessibilityLabel = [NSString stringWithFormat:L(@"Listen: %@"), m[@"title"]];
        r.record = OVSmallPill(OVGhostButton(L(@"Record"), @"mic.fill", self, @selector(record:)));
        r.choose = OVSmallPill(OVGhostButton(@"", @"folder", self, @selector(choose:)));   // icon only: the state keeps the room
        r.choose.accessibilityLabel = L(@"File…");
        r.choose.toolTip = L(@"Use a recording of this mood. A long one is fine: its best 6–14 s are used.");
        r.remove = OVSmallPill(OVGhostButton(@"", @"trash", self, @selector(removeMood:)));
        r.remove.accessibilityLabel = [NSString stringWithFormat:L(@"Remove the %@ sample"), m[@"title"]];
        r.remove.toolTip = L(@"Move this mood’s sample to the Trash");
        for (NSButton *b in @[r.play, r.record, r.choose, r.remove]) b.identifier = r.mood;
        [icon.widthAnchor constraintEqualToConstant:20].active = YES;
        NSStackView *row = OVHStack(@[icon, title, r.play, r.state, r.record, r.choose, r.remove], 8);
        row.alignment = NSLayoutAttributeCenterY;
        [self.rows addObject:r];
        [lines addObject:row];
    }
    self.mineButton = OVButtonHeight(OVGhostButton(L(@"From a long recording…"), @"waveform.badge.magnifyingglass", self, @selector(mine:)), 28);
    self.mineButton.toolTip = L(@"Choose an interview, a podcast or any long recording of this voice: the app finds where this person speaks and picks a sample for each mood by intonation, for you to check by ear.");
    NSStackView *box = OVFillStack(lines, 10);
    [box setCustomSpacing:14 afterView:hint];
    self.view = OVStepCardWithAccessory(0, @"theatermasks", L(@"Moods"), self.mineButton, box);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:OVPlayerDidChangeNotification object:nil];
    return self;
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; [self.timer invalidate]; }

- (void)setVoice:(OVVoice *)voice {
    if (![voice.identifier isEqualToString:_voice.identifier]) { [self stopRecording]; [self.errors removeAllObjects]; }
    _voice = voice;
    [self refresh];
}

- (OVMoodRow *)rowFor:(id)sender {
    NSString *mood = [sender isKindOfClass:NSView.class] ? ((NSView *)sender).identifier : nil;
    for (OVMoodRow *r in self.rows) if ([r.mood isEqualToString:mood]) return r;
    return nil;
}

- (void)refresh {
    OVVoice *v = self.voice;
    BOOL recording = self.recorder.recording;
    OVPlayer *p = [OVPlayer shared];
    for (OVMoodRow *r in self.rows) {
        BOOL has = [v hasMood:r.mood], mine = recording && [self.recordingMood isEqualToString:r.mood];
        NSString *secs = has ? OVFormatDuration([v.moods[r.mood][@"seconds"] doubleValue] ?: OVAudioDuration([v moodReferencePath:r.mood])) : nil;
        NSString *err = self.errors[r.mood];
        r.state.stringValue = mine ? [NSString stringWithFormat:L(@"Recording… %@"), OVFormatDuration(self.recorder.currentTime)]
            : [self.cloning containsObject:r.mood] ? [NSString stringWithFormat:L(@"%@ · cloning…"), secs ?: @""]
            : err ? err
            : !has ? L(@"no sample")
            : [v moodReady:r.mood] ? [NSString stringWithFormat:@"✓ %@", secs]
            : [NSString stringWithFormat:L(@"%@ · not cloned yet"), secs];
        r.state.textColor = OVColor(err ? OVRoleWarn : (!mine && has && [v moodReady:r.mood] && ![self.cloning containsObject:r.mood]) ? OVRoleOK : OVRoleMuted);
        r.state.toolTip = err ?: v.moods[r.mood][@"refText"];
        r.play.hidden = !has;
        r.play.image = [NSImage imageWithSystemSymbolName:has && p.playing && [p.currentPath isEqualToString:[v moodReferencePath:r.mood]] ? @"stop.fill" : @"play.fill"
                                 accessibilityDescription:nil];
        // the trash keeps its place when there is nothing to remove, so the Record buttons stay in one column
        r.remove.alphaValue = has ? 1 : 0;
        r.record.title = mine ? L(@"Stop") : L(@"Record");
        r.record.image = [NSImage imageWithSystemSymbolName:mine ? @"stop.fill" : @"mic.fill" accessibilityDescription:nil];
        r.record.enabled = v != nil && (!recording || mine);
        r.choose.enabled = v != nil && !recording;
        r.remove.enabled = has && !recording && ![self.cloning containsObject:r.mood];
    }
    self.mineButton.enabled = !recording;
}

#pragma mark Actions

- (void)play:(NSButton *)b {
    OVMoodRow *r = [self rowFor:b];
    if (r && [self.voice hasMood:r.mood]) [[OVPlayer shared] toggle:[self.voice moodReferencePath:r.mood]];
}

- (void)mine:(id)s { if (self.onMine) self.onMine(); }

- (void)removeMood:(NSButton *)b {
    OVMoodRow *r = [self rowFor:b];
    OVVoice *v = self.voice;
    if (!r || !v) return;
    NSString *path = [v moodReferencePath:r.mood];
    if ([[OVPlayer shared].currentPath isEqualToString:path]) [[OVPlayer shared] stop];
    [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:path] resultingItemURL:nil error:nil];   // recoverable from the Trash
    [v removeMood:r.mood];
    [self.errors removeObjectForKey:r.mood];
    [v save];
    [self refresh];
}

- (void)choose:(NSButton *)b {
    OVMoodRow *r = [self rowFor:b];
    if (!r || !self.voice) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedContentTypes = @[UTTypeAudio, UTTypeMovie];
    panel.message = [NSString stringWithFormat:L(@"A recording of this voice in the mood “%@”"), [self titleOf:r.mood]];
    NSString *mood = r.mood;
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse res) {
        if (res == NSModalResponseOK && panel.URL) [self useSample:panel.URL.path mood:mood];
    }];
}

- (NSString *)titleOf:(NSString *)mood {
    for (NSDictionary *m in [OVSettings moods]) if ([m[@"id"] isEqualToString:mood]) return m[@"title"];
    return mood;
}

/// Copies the file in as the mood's sample and clones it.
- (void)useSample:(NSString *)path mood:(NSString *)mood {
    OVVoice *v = self.voice;
    if (!v) return;
    if (![v setMoodSample:path mood:mood]) { self.errors[mood] = L(@"Couldn’t save the sample"); [self refresh]; return; }
    [v save];
    [self cloneMood:mood];
}

- (void)cloneMood:(NSString *)mood {
    OVVoice *v = self.voice;
    if (!v) return;
    [self.errors removeObjectForKey:mood];
    [self.cloning addObject:mood];
    [self refresh];
    __weak typeof(self) w = self;
    OVCloneMood(v, mood, ^(NSString *msg) { if (w.onStatus) w.onStatus(msg); }, ^(NSString *error) {
        [w.cloning removeObject:mood];
        if (error) w.errors[mood] = error;
        else if (w.onStatus) w.onStatus([NSString stringWithFormat:L(@"The mood “%@” is ready — pick it on the Speech page."), [w titleOf:mood]]);
        [w refresh];
    });
}

#pragma mark Recording

- (void)record:(NSButton *)b {
    OVMoodRow *r = [self rowFor:b];
    if (!r || !self.voice) return;
    if (self.recorder.recording) { [self.recorder stop]; return; }
    [[OVPlayer shared] stop];
    NSString *mood = r.mood;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!granted) {
                if (self.onStatus) self.onStatus(L(@"No access to the microphone. Allow it in System Settings → Privacy & Security → Microphone."));
                return;
            }
            [self startRecording:mood];
        });
    }];
}

- (void)startRecording:(NSString *)mood {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"OmniVoiceUA"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"mood-%@.wav", mood]];
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    NSDictionary *settings = @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @24000, AVNumberOfChannelsKey: @1,
                               AVLinearPCMBitDepthKey: @16, AVLinearPCMIsFloatKey: @NO, AVLinearPCMIsBigEndianKey: @NO};
    NSError *err = nil;
    self.recorder = [[AVAudioRecorder alloc] initWithURL:[NSURL fileURLWithPath:path] settings:settings error:&err];
    self.recorder.delegate = self;
    self.recordingLimit = MoodRecordLimit();
    if (![self.recorder recordForDuration:self.recordingLimit]) {
        if (self.onStatus) self.onStatus(err.localizedDescription ?: L(@"Couldn’t start recording"));
        self.recorder = nil;
        return;
    }
    self.recordingMood = mood;
    self.recordingVoiceId = self.voice.identifier;
    if (self.onStatus) self.onStatus([NSString stringWithFormat:L(@"Speak in the mood “%@”: say something the way you would in it, 6–14 s is plenty. Stop when you are done."), [self titleOf:mood]]);
    __weak typeof(self) w = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [w refresh]; }];
    [self refresh];
}

- (void)stopRecording {
    if (self.recorder.recording) [self.recorder stop];
}

- (void)audioRecorderDidFinishRecording:(AVAudioRecorder *)r successfully:(BOOL)ok {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.timer invalidate];
        self.timer = nil;
        NSString *path = r.url.path, *mood = self.recordingMood;
        BOOL same = [self.recordingVoiceId isEqualToString:self.voice.identifier ?: @""];
        NSTimeInterval limit = self.recordingLimit;
        self.recorder = nil;
        self.recordingMood = nil;
        self.recordingVoiceId = nil;
        NSTimeInterval dur = ok ? OVAudioDuration(path) : 0;
        if (same && dur >= limit - 0.3) {   // the limit stopped it: end at the last pause, not inside a word
            NSTimeInterval end = OVLastPauseEnd(path, 4, 0.15);
            NSString *tmp = [path.stringByDeletingPathExtension stringByAppendingString:@".cut.wav"];
            if (end >= OVTrimMinKeep && end < dur - 0.05 && OVTrimAudioFile(path, tmp, 0, end, OVTrimDefaultFade, nil)) {
                [NSFileManager.defaultManager removeItemAtPath:path error:nil];
                [NSFileManager.defaultManager moveItemAtPath:tmp toPath:path error:nil];
                dur = OVAudioDuration(path);
            }
        }
        if (same && mood && dur >= 1.5) [self useSample:path mood:mood];
        else if (same && mood) self.errors[mood] = L(@"The recording is too short");
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        [self refresh];
    });
}

@end
