/* audience: machine */
/* WiFi cell data source (PR136, CEO request 18-nov-2026: "un medidor que me
 * muestre cuál es la conexión actual... sutil, dentro de Codenotch").
 *
 * Three layers, deliberately kept apart because they cost very different
 * amounts (see the 18-nov conversation):
 *   1. Signal (RSSI, noise, link rate to the router) -- CoreWLAN, free.
 *   2. Live traffic (bytes in/out per second on the WiFi interface) -- the
 *      kernel's interface counters via getifaddrs(), free.
 *   3. Speed test (real download/upload capacity) -- /usr/bin/networkQuality,
 *      EXPENSIVE: saturates the line for ~15 s and moves hundreds of MB. Never
 *      automatic; only from an explicit, confirmed menu action.
 *
 * Layers 1 and 2 are sampled together on ONE timer. -stop invalidates that
 * timer and drops the CoreWLAN client, so a disabled WiFi cell does zero
 * reads (CEO requirement: "si lo desactivo... que no consuma"). Verified
 * without any permission prompt on macOS 14.8.5 (18-nov-2026 probe). */
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VPWiFiQuality) {
    VPWiFiQualityNone,  /* off / not associated */
    VPWiFiQualityGood,  /* >= -60 dBm */
    VPWiFiQualityFair,  /* -61 .. -70 dBm */
    VPWiFiQualityPoor   /* < -70 dBm */
};

@interface VPWiFiReading : NSObject
@property (nonatomic) BOOL powerOn;
@property (nonatomic) BOOL associated;
@property (nonatomic) NSInteger rssi;          /* dBm, e.g. -80 */
@property (nonatomic) NSInteger noise;         /* dBm, e.g. -90 */
@property (nonatomic) double linkRateMbps;     /* PHY rate to the router */
@property (nonatomic, copy, nullable) NSString *ssid; /* may be nil without Location permission */
@property (nonatomic) NSInteger channel;
@property (nonatomic, copy, nullable) NSString *bandLabel;  /* "5 GHz" */
@property (nonatomic) NSInteger channelWidthMHz;
@property (nonatomic) double downMbps;         /* live traffic, megabits/s */
@property (nonatomic) double upMbps;
@property (nonatomic, readonly) VPWiFiQuality quality;
@property (nonatomic, readonly) double signalFraction; /* 0..1, -90 dBm -> 0, -50 dBm -> 1 */
@end

@interface VPSpeedTestResult : NSObject
@property (nonatomic) double downMbps;
@property (nonatomic) double upMbps;
@property (nonatomic, strong) NSDate *date;
@end

@interface VPWiFiMonitor : NSObject
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly, getter=isSpeedTestRunning) BOOL speedTestRunning;
@property (nonatomic, strong, readonly, nullable) VPWiFiReading *lastReading;
@property (nonatomic, strong, readonly, nullable) VPSpeedTestResult *lastSpeedTest;
/* Called on the main thread after every sample and when a speed test ends. */
@property (nonatomic, copy, nullable) void (^onUpdate)(void);

- (void)start;   /* idempotent; samples every 2 s */
- (void)stop;    /* idempotent; zero reads afterwards */
/* Runs networkQuality once. Caller is responsible for confirming with the
 * user first. Ignored if one is already running. */
- (void)runSpeedTest;
@end

NS_ASSUME_NONNULL_END
