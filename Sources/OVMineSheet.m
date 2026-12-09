#import "OVMineSheet.h"
#import "OVMoodsCard.h"
#import "OVPages.h"
#import "OVUI.h"
#import "OVDesign.h"
#import "OVLocale.h"
#import "OVWorker.h"
#import "OVPaths.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface OVMineRow : NSObject
@property (copy) NSString *mood;
@property NSButton *keep, *play;
@property OVSegmented *pick;
@property NSArray<NSDictionary *> *candidates;
@end
@implementation OVMineRow
@end

@interface OVMineSheet ()
@property NSWindow *window, *parent;
@property OVVoice *voice;
@property (copy) NSString *audio, *outDir;
@property NSTextField *status, *summary;
@property NSProgressIndicator *bar;
@property OVPopup *speakerPopup;
@property NSButton *speakerPlay, *saveButton, *cancelButton, *mainBox;
@property NSStackView *results;
@property NSMutableArray<OVMineRow *> *rows;
@property NSArray<NSDictionary *> *speakers;
@property BOOL busy;
@property (copy) void (^mainSample)(NSString *);
@property (copy) void (^finished)(BOOL);
@end

static OVMineSheet *shown;   // the sheet keeps its controller alive

@implementation OVMineSheet

+ (void)runForVoice:(OVVoice *)voice window:(NSWindow *)window mainSample:(void (^)(NSString *))mainSample finished:(void (^)(BOOL))finished {
    if (shown || !voice || !window) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedContentTypes = @[UTTypeAudio, UTTypeMovie];
    panel.message = L(@"An interview, a podcast or any long recording where this voice speaks (up to 90 minutes)");
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse res) {
        if (res != NSModalResponseOK || !panel.URL) return;
        dispatch_async(dispatch_get_main_queue(), ^{   // the open panel has to be gone before the next sheet comes
            OVMineSheet *s = [OVMineSheet new];
            s.voice = voice;
            s.parent = window;
            s.audio = panel.URL.path;
            s.mainSample = mainSample;
            s.finished = finished;
            s.outDir = [[NSTemporaryDirectory() stringByAppendingPathComponent:@"OmniVoiceUA"] stringByAppendingPathComponent:@"moods-mine"];
            [s build];
            shown = s;
            [window beginSheet:s.window completionHandler:^(NSModalResponse r) { shown = nil; }];
            [s analyze:nil];
        });
    }];
}

- (void)build {
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 720, 520) styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    NSTextField *title = OVLabel(L(@"Moods from a long recording"), 20, NSFontWeightBold, OVColor(OVRoleText));
    NSTextField *file = OVLabel(self.audio.lastPathComponent, 13, NSFontWeightMedium, OVColor(OVRoleMuted));
    file.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [file setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.bar = OVProgressBar();
    self.status = OVWrapLabel(L(@"Starting…"), 13, OVColor(OVRoleMuted));

    self.speakerPopup = [OVPopup popup];
    self.speakerPopup.target = self;
    self.speakerPopup.action = @selector(speakerPicked:);
    self.speakerPopup.accessibilityLabel = L(@"Who is the voice");
    self.speakerPlay = OVPlayButton(self, @selector(playSpeaker:));
    self.speakerPlay.accessibilityLabel = L(@"Listen to this person");
    NSStackView *speakerRow = OVHStack(@[OVLabel(L(@"Voice"), 13, NSFontWeightSemibold, nil), self.speakerPopup, self.speakerPlay, OVSpacer()], 10);
    speakerRow.alignment = NSLayoutAttributeCenterY;
    self.summary = OVWrapLabel(@"", 13, OVColor(OVRoleMuted));

    self.rows = [NSMutableArray array];
    NSMutableArray *cells = [NSMutableArray array];
    for (NSDictionary *m in [OVSettings moods]) {
        OVMineRow *r = [OVMineRow new];
        r.mood = m[@"id"];
        r.keep = [NSButton checkboxWithTitle:m[@"title"] target:nil action:nil];
        r.keep.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
        r.keep.state = NSControlStateValueOn;
        [r.keep.widthAnchor constraintEqualToConstant:120].active = YES;
        r.pick = [OVSegmented segmentedWithItems:@[@[@"1", @""], @[@"2", @""], @[@"3", @""]]];
        r.pick.selectedIndex = 0;
        r.pick.toolTip = L(@"Three candidates, the closest to this mood first");
        r.pick.target = self;
        r.pick.action = @selector(candidatePicked:);
        r.pick.identifier = r.mood;
        r.play = OVPlayButton(self, @selector(playCandidate:));
        r.play.identifier = r.mood;
        r.play.accessibilityLabel = [NSString stringWithFormat:L(@"Listen: %@"), m[@"title"]];
        NSImageView *icon = OVSymbol(OVMoodSymbol(r.mood), 15, OVColor(OVRoleMuted));
        [icon.widthAnchor constraintEqualToConstant:20].active = YES;   // glyphs differ in width: the columns stay straight
        NSStackView *row = OVHStack(@[icon, r.keep, r.pick, r.play, OVSpacer()], 8);
        row.alignment = NSLayoutAttributeCenterY;
        [self.rows addObject:r];
        [cells addObject:row];
    }
    // two columns of four: the whole sheet fits a small window
    NSMutableArray *left = [NSMutableArray array], *right = [NSMutableArray array];
    for (NSUInteger i = 0; i < cells.count; i++) [(i < (cells.count + 1) / 2 ? left : right) addObject:cells[i]];
    NSView *grid = OVColumns(@[OVFillStack(left, 8), OVFillStack(right, 8)], 24);
    NSMutableArray *lines = [NSMutableArray arrayWithObjects:speakerRow, self.summary, grid, nil];
    self.mainBox = [NSButton checkboxWithTitle:L(@"Also make the neutral one the voice’s main sample") target:nil action:nil];
    self.mainBox.state = [NSFileManager.defaultManager fileExistsAtPath:self.voice.referencePath] ? NSControlStateValueOff : NSControlStateValueOn;
    [lines addObject:self.mainBox];
    self.results = OVFillStack(lines, 10);
    [self.results setCustomSpacing:14 afterView:self.summary];
    self.results.hidden = YES;

    self.cancelButton = OVButton(L(@"Cancel"), self, @selector(cancel:));
    self.cancelButton.keyEquivalent = @"\033";
    self.saveButton = OVPrimaryButton(L(@"Save moods"), self, @selector(save:));
    self.saveButton.enabled = NO;
    NSStackView *buttons = OVHStack(@[OVSpacer(), self.cancelButton, self.saveButton], 10);

    NSStackView *body = OVFillStack(@[title, file, self.bar, self.status, self.results, buttons], 12);
    NSView *content = self.window.contentView;
    [content addSubview:body];
    OVPin(body, content, NSEdgeInsetsMake(22, 24, 18, 24));
    [content.widthAnchor constraintEqualToConstant:720].active = YES;
}

#pragma mark Analysis

- (void)analyze:(nullable NSNumber *)speaker {
    self.busy = YES;
    self.saveButton.enabled = NO;
    self.speakerPopup.enabled = NO;
    self.bar.hidden = NO;
    self.bar.doubleValue = 0;
    NSMutableDictionary *req = [@{@"cmd": @"mine_moods", @"audio": self.audio, @"out_dir": self.outDir} mutableCopy];
    if ([NSFileManager.defaultManager fileExistsAtPath:self.voice.referencePath]) req[@"reference"] = self.voice.referencePath;
    if (speaker) req[@"speaker"] = speaker;
    __weak typeof(self) w = self;
    [[OVWorker shared] request:req
                        status:^(NSString *m) { w.status.stringValue = m; }
                      progress:^(double v) { w.bar.doubleValue = v; }
                          done:^(NSDictionary *data, NSString *error) {
        w.busy = NO;
        w.bar.hidden = YES;
        if (error) { w.status.stringValue = error; w.status.textColor = OVColor(OVRoleErr); return; }
        [w show:data];
    }];
}

- (void)show:(NSDictionary *)data {
    self.speakers = data[@"speakers"];
    NSInteger chosen = [data[@"speaker"] integerValue];
    [self.speakerPopup removeAllItems];
    NSInteger n = 0;
    for (NSDictionary *sp in self.speakers) {
        n++;
        NSString *title = [NSString stringWithFormat:L(@"Person %ld · speaks %@"), (long)n, OVFormatDuration([sp[@"seconds"] doubleValue])];
        if ([sp[@"likeness"] isKindOfClass:NSNumber.class] && [sp[@"likeness"] doubleValue] >= 0.5)
            title = [title stringByAppendingFormat:L(@" · like the sample %.0f%%"), [sp[@"likeness"] doubleValue] * 100];
        [self.speakerPopup addItemWithTitle:title];
        self.speakerPopup.lastItem.representedObject = sp;
        if ([sp[@"index"] integerValue] == chosen) [self.speakerPopup selectItem:self.speakerPopup.lastItem];
    }
    self.speakerPopup.enabled = self.speakers.count > 1;
    NSInteger windows = [data[@"windows"] integerValue];
    NSString *note = windows < 8 ? L(@" There is little of this voice in the recording: the moods differ less. A longer one (10 minutes and more) gives better picks.") : @"";
    self.summary.stringValue = [[NSString stringWithFormat:L(@"Picked by intonation from %ld stretches of this voice: pitch, melody, pace and loudness. Listen and keep the ones that sound right; uncheck the rest."), (long)windows]
                                stringByAppendingString:note];
    NSDictionary *cands = data[@"candidates"];
    for (OVMineRow *r in self.rows) {
        r.candidates = cands[r.mood] ?: @[];
        r.keep.enabled = r.candidates.count > 0;
        if (!r.candidates.count) r.keep.state = NSControlStateValueOff;
        r.pick.selectedIndex = 0;
        r.pick.enabled = r.candidates.count > 1;
        r.play.enabled = r.candidates.count > 0;
    }
    self.status.stringValue = [NSString stringWithFormat:L(@"%@ of recording · people found: %ld"), OVFormatDuration([data[@"seconds"] doubleValue]), (long)self.speakers.count];
    self.status.textColor = OVColor(OVRoleMuted);
    self.results.hidden = NO;
    self.saveButton.enabled = YES;
}

- (OVMineRow *)rowFor:(id)sender {
    NSString *mood = [sender isKindOfClass:NSView.class] ? ((NSView *)sender).identifier : nil;
    for (OVMineRow *r in self.rows) if ([r.mood isEqualToString:mood]) return r;
    return nil;
}

- (nullable NSString *)chosenPath:(OVMineRow *)r {
    NSInteger i = MAX(0, MIN(r.pick.selectedIndex, (NSInteger)r.candidates.count - 1));
    return r.candidates.count ? r.candidates[i][@"path"] : nil;
}

- (void)candidatePicked:(OVSegmented *)s {
    OVMineRow *r = [self rowFor:s];
    NSString *p = r ? [self chosenPath:r] : nil;
    if (p) [[OVPlayer shared] play:p];   // picking a candidate plays it: the choice is made by ear
}

- (void)playCandidate:(NSButton *)b {
    OVMineRow *r = [self rowFor:b];
    NSString *p = r ? [self chosenPath:r] : nil;
    if (p) [[OVPlayer shared] toggle:p];
}

- (void)speakerPicked:(id)s {
    NSDictionary *sp = self.speakerPopup.selectedItem.representedObject;
    if (sp && !self.busy) { [[OVPlayer shared] stop]; [self analyze:sp[@"index"]]; }
}

- (void)playSpeaker:(id)s {
    NSDictionary *sp = self.speakerPopup.selectedItem.representedObject;
    if ([sp[@"preview"] length]) [[OVPlayer shared] toggle:sp[@"preview"]];
}

#pragma mark Finish

- (void)close:(BOOL)saved {
    [[OVPlayer shared] stop];
    if (self.busy) [[OVWorker shared] stop];
    [self.parent endSheet:self.window];
    if (self.finished) self.finished(saved);
}

- (void)cancel:(id)s { [self close:NO]; }

- (void)save:(id)s {
    OVVoice *v = self.voice;
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    NSString *neutral = nil;
    for (OVMineRow *r in self.rows) {
        NSString *p = [self chosenPath:r];
        if ([r.mood isEqualToString:@"neutral"]) neutral = p;
        if (r.keep.state != NSControlStateValueOn || !p) continue;
        if ([v setMoodSample:p mood:r.mood]) [kept addObject:r.mood];
    }
    [v save];
    if (self.mainBox.state == NSControlStateValueOn && neutral && self.mainSample) self.mainSample(neutral);
    // the profiles are made one after another (the engine queues them); the Moods card shows each one as it is done
    for (NSString *mood in kept) OVCloneMood(v, mood, nil, ^(NSString *error) { [[OVVoices shared] reload]; });
    [self close:kept.count > 0];
}

@end
