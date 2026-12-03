/* audience: machine */
#import "AppDelegate.h"
#import "NotchWindow.h"
#import "ClaudeUsageFile.h"
#import "ClaudeOAuthUsage.h"
#import "CodexUsageReader.h"

#pragma mark - VPUsageCoordinator

/* Ties the readers to the window controller: polls each source on its own
 * interval and pushes whatever it gets to the rings and the hover card. No
 * view logic lives here, only scheduling and merging. Ported from
 * VP/UsageCoordinator.swift.
 *
 * Review fix #1 consumption: pushClaudeUpdate reads claudeFileReading.isStale
 * and passes it through to the window controller (both the ring's `isStale`
 * flag and the card rows' stale-label set), so a reading older than the
 * 30-minute window is visibly marked instead of shown as if it were fresh. */
@interface VPUsageCoordinator : NSObject
- (instancetype)initWithWindow:(VPNotchWindowController *)window;
- (void)start;
@end

@interface VPUsageCoordinator ()
@property (nonatomic, weak) VPNotchWindowController *window;
/* session + weekly_all + Fable, straight from the live OAuth usage call —
 * see ClaudeOAuthUsage.h for why this replaced the local file (dead:
 * nothing writes it, so its frozen session resets_at eventually falls into
 * the past, and it never had weekly_all at all). */
@property (nonatomic, copy) NSArray<VPLimitRow *> *oauthRows;
/* Whether the Fable row currently sitting in oauthRows is a live reading or
 * one seeded from VPClaudeOAuthUsage's on-disk cache — CEO-reported bug,
 * 29-sep-2026: before this, oauthRows started as @[] on every relaunch and
 * the Fable row simply vanished until the next poll succeeded, which reads
 * as "it forgot how much Fable I used" even though the number was never
 * wrong. Drives whether the row's label goes into pushClaudeUpdate's
 * staleLabels set, same dimming/"· desactualizado" treatment as rows 1/2. */
@property (nonatomic) BOOL fableIsStale;
/* Fallback only, used for the session row until the first successful OAuth
 * poll lands (e.g. right at launch) — see pushClaudeUpdate. */
@property (nonatomic, strong, nullable) VPClaudeUsageReading *claudeFileReading;
@property (nonatomic, strong, nullable) VPLimitRow *codexRow;
@property (nonatomic) BOOL codexInstalled;
/* Last card shape written to stderr, so the same shape is not logged twice. */
@property (nonatomic, copy, nullable) NSString *lastLoggedCardShape;
/* Login watch (3-dec-2026): last health seen and when we last notified, so
 * the macOS notification fires on change and then at most every few hours. */
@property (nonatomic) VPLoginHealth loginHealth;
@property (nonatomic, strong, nullable) NSDate *lastLoginNotice;
@end

@implementation VPUsageCoordinator

- (instancetype)initWithWindow:(VPNotchWindowController *)window {
    self = [super init];
    if (self) {
        _window = window;
        /* Seed from the persisted cache instead of starting empty, so a
         * relaunch shows the last real Fable reading (marked stale if it's
         * more than 30 min old) rather than no row at all until the first
         * poll — see the property comment above and ClaudeOAuthUsage.h. */
        VPLimitRow *cachedFable = [VPClaudeOAuthUsage cachedFableRow];
        _oauthRows = cachedFable ? @[cachedFable] : @[];
        _fableIsStale = [VPClaudeOAuthUsage cachedFableRowIsStale];
    }
    return self;
}

static NSString *const kVPFableRowLabel = @"Fable esta semana · límite propio";

/* Replaces rows by label, keeps everything else. A plain full-array
 * replacement would let a poll that only found session/weekly_all this
 * round (no weekly_scoped/Fable entry) silently wipe a Fable row that was
 * already showing — including one just seeded from the on-disk cache. */
- (void)mergeOAuthRows:(NSArray<VPLimitRow *> *)newRows {
    NSMutableDictionary<NSString *, VPLimitRow *> *byLabel = [NSMutableDictionary dictionary];
    for (VPLimitRow *row in self.oauthRows) byLabel[row.label] = row;
    for (VPLimitRow *row in newRows) byLabel[row.label] = row;
    self.oauthRows = byLabel.allValues;
}

/* How often the keychain-backed OAuth call runs. Was 60s until 23-sep-2026.
 *
 * That 60s cadence was the multiplier on the password-dialog bug: every tick
 * did TWO keychain reads (planLabel + pollWithCompletion), so once the
 * `claude` CLI's token refresh had reset the item's partition list, the user
 * got two dialogs a minute until they gave up. The dialog itself is now
 * impossible (see +disableKeychainUserInteraction), and the two rows the user
 * looks at most — "Sesión actual" and "Esta semana · todos los modelos" — no
 * longer come from here at all: they come from ~/.claude/state/usage-5h.json,
 * refreshed every 15s with no keychain and no network.
 *
 * So this call is now only responsible for the third row (Fable's own weekly
 * limit), which genuinely has no other source — it is not in the status
 * line's payload (checked live 23-sep-2026: `rate_limits` carries exactly
 * `five_hour` and `seven_day`, with no per-model breakdown). A weekly quota
 * does not move meaningfully in 60 seconds, so 15 minutes is plenty. */
static const NSTimeInterval kVPOAuthPollInterval = 2 * 60; /* was 15 min; 20-oct-2026: the dialog is impossible now and the CEO wants live numbers */

- (void)start {
    [self refreshClaudeFile];
    [self refreshSessionState];
    [self refreshCodex];
    [self pollFable];

    __weak typeof(self) weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:15 repeats:YES block:^(NSTimer *_Nonnull timer) {
        [weakSelf refreshClaudeFile];
    }];
    [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *_Nonnull timer) {
        [weakSelf refreshSessionState];
    }];
    [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *_Nonnull timer) {
        [weakSelf refreshCodex];
    }];
    [NSTimer scheduledTimerWithTimeInterval:kVPOAuthPollInterval repeats:YES block:^(NSTimer *_Nonnull timer) {
        [weakSelf pollFable];
    }];
}

- (void)refreshClaudeFile {
    self.claudeFileReading = [VPClaudeUsageFile read];
    [self pushClaudeUpdate];
}

/* The live OAuth "Sesión actual" row, if the last successful poll had one. */
- (nullable VPLimitRow *)oauthSessionRow {
    return [self oauthRowWithLabel:@"Sesión actual"];
}

- (nullable VPLimitRow *)oauthRowWithLabel:(NSString *)label {
    for (VPLimitRow *row in self.oauthRows) {
        if ([row.label isEqualToString:label]) return row;
    }
    return nil;
}

/* The desktop app's usage log has no resets_at, so a row built from it would
 * show no reset time. Keep its fresher percentage and borrow the reset time
 * from the live OAuth row of the same window, if that one is still in the
 * future (CEO request, 20-oct-2026: always show when it resets). */
- (VPLimitRow *)row:(VPLimitRow *)fileRow withResetFrom:(nullable VPLimitRow *)oauthRow {
    if (fileRow.resetsAt || !oauthRow.resetsAt) return fileRow;
    if ([oauthRow.resetsAt timeIntervalSinceNow] <= 0) return fileRow;
    return [[VPLimitRow alloc] initWithLabel:fileRow.label usedPercent:fileRow.usedPercent resetsAt:oauthRow.resetsAt];
}

/* Which row the "Sesión actual" ring and card should show, and whether it is
 * stale. 23-sep-2026: the local file is now the PRIMARY source, not the
 * fallback — it refreshes every 15s from the status line with no keychain and
 * no network, whereas the OAuth call now only runs every 15 min and stops
 * entirely when the keychain is unreadable. The OAuth reading is kept as the
 * fallback for the case the file is missing or has gone stale (nobody has
 * used Claude Code for over 30 minutes, so nothing has written it). */
- (nullable VPLimitRow *)sessionRowIsStale:(BOOL *)outStale {
    VPClaudeUsageReading *reading = self.claudeFileReading;
    if (reading.fiveHour && !reading.isStale) {
        if (outStale) *outStale = NO;
        return [self row:reading.fiveHour withResetFrom:[self oauthSessionRow]];
    }
    VPLimitRow *oauthRow = [self oauthSessionRow];
    if (oauthRow) {
        if (outStale) *outStale = NO;
        return oauthRow;
    }
    /* Nothing fresh anywhere: show the old file reading, marked stale, rather
     * than an empty ring. Never a made-up number. */
    if (outStale) *outStale = reading.fiveHour ? reading.isStale : NO;
    return reading.fiveHour;
}

/* Same rule for "Esta semana · todos los modelos": the status line's
 * `seven_day` block covers it, so it no longer needs the keychain either. */
- (nullable VPLimitRow *)weeklyAllRowIsStale:(BOOL *)outStale {
    NSString *label = @"Esta semana · todos los modelos";
    VPClaudeUsageReading *reading = self.claudeFileReading;
    if (reading.sevenDay && !reading.isStale) {
        if (outStale) *outStale = NO;
        return [self row:reading.sevenDay withResetFrom:[self oauthRowWithLabel:label]];
    }
    VPLimitRow *oauthRow = [self oauthRowWithLabel:label];
    if (oauthRow) {
        if (outStale) *outStale = NO;
        return oauthRow;
    }
    if (outStale) *outStale = reading.sevenDay ? reading.isStale : NO;
    return reading.sevenDay;
}

- (void)refreshSessionState {
    VPSessionFlags *flags = [VPSessionState currentClaudeFlags];
    BOOL isStale = NO;
    VPLimitRow *sessionRow = [self sessionRowIsStale:&isStale];
    [self.window updateClaudeWithHeadlinePercent:(sessionRow ? @(sessionRow.usedPercent) : nil)
                                        isWorking:flags.isWorking
                                        isWaiting:flags.isWaiting
                                          isStale:isStale];
}

- (void)pollFable {
    /* CEO-reported bug, 22-sep-2026: the plan label ("Max 5x", "Pro"...) was
     * only ever read once in -start, so a plan change on the account (e.g.
     * downgrading from Max to Pro) never showed up without quitting and
     * relaunching the app. It reads the same keychain item this poll already
     * hits, so riding along here still costs nothing — no new timer.
     *
     * 23-sep-2026: this now runs every 15 min rather than every 60s, and
     * +planLabel falls back to the last value it really read when the
     * keychain is unreadable, so a plan change shows up within a quarter of
     * an hour instead of instantly. That is the right trade: the alternative
     * was two keychain touches a minute, which is what made the password
     * dialog unbearable. */
    [self.window setClaudePlanLabel:[VPClaudeOAuthUsage planLabel]];
    [self.window setClaudeAccountEmail:[VPClaudeOAuthUsage accountEmail]];

    __weak typeof(self) weakSelf = self;
    [self checkLoginHealth];
    [VPClaudeOAuthUsage pollWithCompletion:^(NSArray<VPLimitRow *> *rows) {
        /* CEO-reported bug, 18-sep-2026: the card flickered between showing
         * only "Sesión actual" and the full 3-row panel. Root cause — this
         * fires every 60s, and ClaudeOAuthUsage completes with an EMPTY
         * array on any transient hiccup (its own 60s throttle racing this
         * timer, a 429, a network blip), which was overwriting the last good
         * reading with nothing. An empty result means "no update this
         * round," not "there is no data," so only a non-empty result may
         * replace what's already showing. */
        if (rows.count > 0) {
            [weakSelf mergeOAuthRows:rows];
            for (VPLimitRow *row in rows) {
                if ([row.label isEqualToString:kVPFableRowLabel]) {
                    weakSelf.fableIsStale = NO;
                    break;
                }
            }
        }
        [weakSelf pushClaudeUpdate];
    }];
}

/* CEO-reported, 3-dec-2026: the dedicated login ended on 16-nov by Anthropic's
 * fixed ~30-day limit and the card kept showing dimmed, frozen numbers for 17
 * days with nothing saying why. This cannot be prevented (only a new browser
 * login renews it), so it is made impossible to miss: 3 days before and once
 * it has ended, the card's email line says so, the settings menu shows it on
 * top next to "Renovar login de Claude…", and macOS shows a notification. */
- (void)checkLoginHealth {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDate *endsAt = nil;
        VPLoginHealth health = [VPClaudeOAuthUsage dedicatedLoginHealthWithEndsAt:&endsAt];
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf applyLoginHealth:health endsAt:endsAt];
        });
    });
}

- (void)applyLoginHealth:(VPLoginHealth)health endsAt:(nullable NSDate *)endsAt {
    NSString *warning = nil;
    NSTimeInterval repeatEvery = 0;
    if (health == VPLoginHealthEnded) {
        warning = @"Login de Claude caducado: los datos no se actualizan";
        repeatEvery = 4 * 3600;
    } else if (health == VPLoginHealthExpiringSoon) {
        double days = MAX(0, endsAt.timeIntervalSinceNow / 86400.0);
        warning = days < 1 ? @"El login de Claude caduca hoy"
                           : [NSString stringWithFormat:@"El login de Claude caduca en %.0f día%@", ceil(days), ceil(days) == 1 ? @"" : @"s"];
        repeatEvery = 24 * 3600;
    }
    [self.window setClaudeLoginWarning:warning];
    [self.window setClaudeAccountEmail:warning ? [warning stringByAppendingString:@" · menú ▸ Renovar"]
                                               : [VPClaudeOAuthUsage accountEmail]];

    BOOL changed = health != self.loginHealth;
    self.loginHealth = health;
    if (!warning) { self.lastLoginNotice = nil; return; }
    if (!changed && self.lastLoginNotice && [[NSDate date] timeIntervalSinceDate:self.lastLoginNotice] < repeatEvery) return;
    self.lastLoginNotice = [NSDate date];
    fprintf(stderr, "codenotch-vp: login watch -> %s\n", warning.UTF8String);
    NSString *body = [warning stringByAppendingString:@". Renuévalo desde el menú de Codenotch (Renovar login de Claude…)."];
    NSString *esc = [body stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
    task.arguments = @[ @"-e", [NSString stringWithFormat:@"display notification \"%@\" with title \"Codenotch VP\" sound name \"Glass\"", esc] ];
    [task launchAndReturnError:nil];
}

/* One line on stderr (so it lands in /tmp/codenotch-vp.err.log) whenever the
 * SHAPE of the card changes — a row appearing, disappearing, or going stale.
 * Not per-refresh chatter: percentages move constantly and logging those
 * would drown the file.
 *
 * This exists because the 23-sep-2026 rework moved rows 1 and 2 off the
 * keychain and onto a file, and there was no way to tell from outside the app
 * whether the rows were actually being filled — "it compiled" is not evidence
 * that the card renders. Now there is a record. */
- (void)logCardRowsIfChanged:(NSArray<VPLimitRow *> *)rows
                 staleLabels:(NSSet<NSString *> *)staleLabels {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (VPLimitRow *row in rows) {
        [parts addObject:[NSString stringWithFormat:@"%@%@",
                          row.label, [staleLabels containsObject:row.label] ? @" (stale)" : @""]];
    }
    NSString *shape = parts.count > 0 ? [parts componentsJoinedByString:@" | "] : @"(no rows)";
    if ([shape isEqualToString:self.lastLoggedCardShape]) return;
    self.lastLoggedCardShape = shape;
    fprintf(stderr, "codenotch-vp: Claude card rows -> %s\n", shape.UTF8String);
}

/* Builds the three-row Claude card in the approved order. 23-sep-2026: rows 1
 * and 2 now come from ClaudeUsageFile (no keychain, no network — as of
 * 29-sep-2026 that reader itself merges the statusline sink and the desktop
 * app's own usage log, whichever is fresher) and only row 3 still depends on
 * the OAuth call. When the keychain is unreadable — which is the normal
 * state after the `claude` CLI refreshes its token and wipes the item's
 * partition list — row 3 falls back to the on-disk cache (dimmed, marked
 * "· desactualizado" once it's over 30 min old) rather than either
 * disappearing outright or inventing a number. It is omitted entirely only
 * when nothing has ever been read successfully, i.e. `oauthRows` is still
 * empty and there is no cache. */
- (void)pushClaudeUpdate {
    NSMutableArray<VPLimitRow *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *staleLabels = [NSMutableSet set];

    BOOL sessionStale = NO;
    VPLimitRow *sessionRow = [self sessionRowIsStale:&sessionStale];
    if (sessionRow) {
        [rows addObject:sessionRow];
        if (sessionStale) [staleLabels addObject:sessionRow.label];
    }

    BOOL weeklyStale = NO;
    VPLimitRow *weeklyRow = [self weeklyAllRowIsStale:&weeklyStale];
    if (weeklyRow) {
        [rows addObject:weeklyRow];
        if (weeklyStale) [staleLabels addObject:weeklyRow.label];
    }

    /* Row 3: Fable's own weekly limit. Only the OAuth call has it — the
     * status line's payload carries no per-model breakdown (verified live,
     * 23-sep-2026). Omitted entirely when we have never managed to read it. */
    for (VPLimitRow *row in self.oauthRows) {
        if (row == sessionRow || row == weeklyRow) continue;
        if ([row.label isEqualToString:@"Sesión actual"]) continue;
        if ([row.label isEqualToString:@"Esta semana · todos los modelos"]) continue;
        [rows addObject:row];
        if ([row.label isEqualToString:kVPFableRowLabel] && self.fableIsStale) {
            [staleLabels addObject:row.label];
        }
    }
    [self.window setClaudeCardRows:rows staleLabels:staleLabels];
    [self.window updateClaudeWeeklyPercent:(weeklyRow ? @(weeklyRow.usedPercent) : nil) isStale:weeklyStale];
    [self logCardRowsIfChanged:rows staleLabels:staleLabels];

    VPSessionFlags *flags = [VPSessionState currentClaudeFlags];
    [self.window updateClaudeWithHeadlinePercent:(sessionRow ? @(sessionRow.usedPercent) : nil)
                                        isWorking:flags.isWorking
                                        isWaiting:flags.isWaiting
                                          isStale:sessionStale];
}

- (void)refreshCodex {
    self.codexInstalled = [VPCodexUsageReader isInstalled];
    if (!self.codexInstalled) {
        self.codexRow = nil;
        [self.window updateCodexWeeklyPercent:nil];
        [self.window updateCodexWithHeadlinePercent:nil installed:NO];
        [self.window setCodexCardRows:@[] installed:NO];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [VPCodexUsageReader pollWithCompletion:^(NSArray<VPLimitRow *> *rows) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        VPLimitRow *row = rows.firstObject;
        strongSelf.codexRow = row;
        NSNumber *pct = row ? @(row.usedPercent) : nil;
        VPLimitRow *weekly = rows.count > 1 ? rows[1] : nil;
        [strongSelf.window updateCodexWeeklyPercent:(weekly ? @(weekly.usedPercent) : nil)];
        [strongSelf.window updateCodexWithHeadlinePercent:pct installed:YES];
        [strongSelf.window setCodexCardRows:rows installed:YES];
    }];
}

@end

#pragma mark - VPAppDelegate

@interface VPAppDelegate ()
@property (nonatomic, strong, nullable) VPNotchWindowController *windowController;
@property (nonatomic, strong, nullable) VPUsageCoordinator *coordinator;
@end

@implementation VPAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    /* FIRST thing this app does, before any window or timer exists: make it
     * impossible for this process to ever put a keychain password dialog on
     * the user's screen. See ClaudeOAuthUsage.m for the measured root cause
     * and A/B. A status widget in the notch has no business interrupting
     * anyone, least of all at 3am. */
    [VPClaudeOAuthUsage disableKeychainUserInteraction];

    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

    /* No menu-bar icon (CEO feedback, 18-sep-2026: keeps the top bar
     * uncluttered) -- the menu (Salir) lives on the pill itself now, via
     * right-click, in VPNotchContentView.rightMouseDown:. */
    VPNotchWindowController *controller = [VPNotchWindowController new];
    self.windowController = controller;
    [controller show];

    VPUsageCoordinator *coordinator = [[VPUsageCoordinator alloc] initWithWindow:controller];
    self.coordinator = coordinator;
    [coordinator start];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return NO;
}

@end
