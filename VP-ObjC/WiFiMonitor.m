/* audience: machine */
#import "WiFiMonitor.h"
#import <CoreWLAN/CoreWLAN.h>
#include <ifaddrs.h>
#include <net/if.h>

@implementation VPWiFiReading

- (VPWiFiQuality)quality {
    if (!self.powerOn || !self.associated) return VPWiFiQualityNone;
    if (self.rssi >= -60) return VPWiFiQualityGood;
    if (self.rssi >= -70) return VPWiFiQualityFair;
    return VPWiFiQualityPoor;
}

- (double)signalFraction {
    if (!self.powerOn || !self.associated) return 0;
    return MAX(0, MIN(1, (self.rssi + 90) / 40.0));
}

@end

@implementation VPSpeedTestResult
@end

@interface VPWiFiMonitor ()
@property (nonatomic, strong, nullable) NSTimer *timer;
@property (nonatomic, strong, nullable) CWWiFiClient *client;
@property (nonatomic, readwrite, nullable) VPWiFiReading *lastReading;
@property (nonatomic, readwrite, nullable) VPSpeedTestResult *lastSpeedTest;
@property (nonatomic, readwrite) BOOL speedTestRunning;
/* Previous counter sample. if_data's byte counters are 32-bit on macOS and
 * wrap at 4 GiB, so deltas are taken in uint32 arithmetic (one wrap per 2 s
 * would need >2 GB/s, impossible on this link). */
@property (nonatomic) uint32_t prevIn;
@property (nonatomic) uint32_t prevOut;
@property (nonatomic, strong, nullable) NSDate *prevAt;
@property (nonatomic, copy, nullable) NSString *prevInterface;
@end

static NSTimeInterval const kVPWiFiSampleInterval = 2.0;

static BOOL VPReadCounters(NSString *ifname, uint32_t *outIn, uint32_t *outOut) {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return NO;
    BOOL found = NO;
    for (struct ifaddrs *p = list; p; p = p->ifa_next) {
        if (!p->ifa_addr || p->ifa_addr->sa_family != AF_LINK) continue;
        if (strcmp(p->ifa_name, ifname.UTF8String) != 0) continue;
        struct if_data *d = (struct if_data *)p->ifa_data;
        if (!d) continue;
        *outIn = d->ifi_ibytes;
        *outOut = d->ifi_obytes;
        found = YES;
        break;
    }
    freeifaddrs(list);
    return found;
}

@implementation VPWiFiMonitor

- (BOOL)isRunning { return self.timer != nil; }

- (void)start {
    if (self.timer) return;
    self.client = [CWWiFiClient sharedWiFiClient];
    self.prevAt = nil;
    [self sample];
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:kVPWiFiSampleInterval repeats:YES block:^(NSTimer *_Nonnull t) {
        [weakSelf sample];
    }];
    /* Lets macOS coalesce this wake-up with others -- the 2 s cadence does
     * not need to be exact. */
    self.timer.tolerance = 0.5;
}

- (void)stop {
    [self.timer invalidate];
    self.timer = nil;
    self.client = nil;
    self.prevAt = nil;
    self.lastReading = nil;
}

- (void)sample {
    CWInterface *wi = self.client.interface;
    VPWiFiReading *r = [VPWiFiReading new];
    if (!wi) {
        self.lastReading = r;
        if (self.onUpdate) self.onUpdate();
        return;
    }
    r.powerOn = wi.powerOn;
    r.rssi = wi.rssiValue;
    r.noise = wi.noiseMeasurement;
    r.linkRateMbps = wi.transmitRate;
    r.associated = r.powerOn && r.rssi != 0 && wi.wlanChannel != nil;
    r.ssid = wi.ssid;
    CWChannel *ch = wi.wlanChannel;
    if (ch) {
        r.channel = ch.channelNumber;
        switch (ch.channelBand) {
            case kCWChannelBand2GHz: r.bandLabel = @"2,4 GHz"; break;
            case kCWChannelBand5GHz: r.bandLabel = @"5 GHz"; break;
            case kCWChannelBand6GHz: r.bandLabel = @"6 GHz"; break;
            default: r.bandLabel = nil; break;
        }
        switch (ch.channelWidth) {
            case kCWChannelWidth20MHz: r.channelWidthMHz = 20; break;
            case kCWChannelWidth40MHz: r.channelWidthMHz = 40; break;
            case kCWChannelWidth80MHz: r.channelWidthMHz = 80; break;
            case kCWChannelWidth160MHz: r.channelWidthMHz = 160; break;
            default: r.channelWidthMHz = 0; break;
        }
    }

    NSString *ifname = wi.interfaceName;
    uint32_t inB = 0, outB = 0;
    if (ifname && VPReadCounters(ifname, &inB, &outB)) {
        NSDate *now = [NSDate date];
        if (self.prevAt && [self.prevInterface isEqualToString:ifname]) {
            NSTimeInterval dt = [now timeIntervalSinceDate:self.prevAt];
            if (dt > 0.2) {
                uint32_t dIn = inB - self.prevIn;
                uint32_t dOut = outB - self.prevOut;
                r.downMbps = (dIn * 8.0) / dt / 1e6;
                r.upMbps = (dOut * 8.0) / dt / 1e6;
            }
        }
        self.prevIn = inB;
        self.prevOut = outB;
        self.prevAt = now;
        self.prevInterface = ifname;
    }
    self.lastReading = r;
    if (self.onUpdate) self.onUpdate();
}

- (void)runSpeedTest {
    if (self.speedTestRunning) return;
    self.speedTestRunning = YES;
    if (self.onUpdate) self.onUpdate();

    NSString *ifname = self.client.interface.interfaceName ?: [CWWiFiClient sharedWiFiClient].interface.interfaceName;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/networkQuality"];
        NSMutableArray *args = [NSMutableArray arrayWithObject:@"-c"];
        if (ifname.length) [args addObjectsFromArray:@[@"-I", ifname]];
        task.arguments = args;
        NSPipe *pipe = [NSPipe pipe];
        task.standardOutput = pipe;
        task.standardError = [NSFileHandle fileHandleWithNullDevice];

        VPSpeedTestResult *result = nil;
        NSError *err = nil;
        if ([task launchAndReturnError:&err]) {
            /* Hard stop: never let a hung test keep the line saturated. */
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60 * NSEC_PER_SEC)),
                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                if (task.isRunning) [task terminate];
            });
            NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
            [task waitUntilExit];
            NSDictionary *json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if ([json isKindOfClass:[NSDictionary class]]) {
                NSNumber *dl = json[@"dl_throughput"];
                NSNumber *ul = json[@"ul_throughput"];
                if ([dl isKindOfClass:[NSNumber class]] || [ul isKindOfClass:[NSNumber class]]) {
                    result = [VPSpeedTestResult new];
                    result.downMbps = [dl isKindOfClass:[NSNumber class]] ? dl.doubleValue / 1e6 : 0;
                    result.upMbps = [ul isKindOfClass:[NSNumber class]] ? ul.doubleValue / 1e6 : 0;
                    result.date = [NSDate date];
                }
            }
        }
        fprintf(stderr, "codenotch-vp: speed test %s\n",
                result ? [NSString stringWithFormat:@"down %.1f up %.1f Mb/s", result.downMbps, result.upMbps].UTF8String
                       : "failed");
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) s = weakSelf;
            if (!s) return;
            if (result) s.lastSpeedTest = result;
            s.speedTestRunning = NO;
            if (s.onUpdate) s.onUpdate();
        });
    });
}

@end
