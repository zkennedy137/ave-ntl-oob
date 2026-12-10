#import <UIKit/UIKit.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreVideo/CoreVideo.h>

static FILE *gLog;
static void L(NSString *fmt, ...) {
  if (!gLog) return;
  va_list a; va_start(a, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:a];
  va_end(a);
  fprintf(gLog, "%s\n", s.UTF8String);
  fflush(gLog);
  fsync(fileno(gLog));
}
static void cb(void *r, void *src, OSStatus st, VTEncodeInfoFlags f, CMSampleBufferRef b) {
  (void)r; (void)src; (void)st; (void)f; (void)b;
}
static void run(void) {
  NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
  gLog = fopen([docs stringByAppendingPathComponent:@"ave.txt"].UTF8String, "w");
  if (!gLog) return;

  CVPixelBufferRef pb = NULL;
  CVPixelBufferCreate(NULL, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, NULL, &pb);
  NSDictionary *spec = @{ @"EnableHardwareAcceleratedVideoEncoder": @YES,
                          @"RequireHardwareAcceleratedVideoEncoder": @YES };

  VTCompressionSessionRef s = NULL;
  OSStatus st = VTCompressionSessionCreate(NULL, 1920, 1080, kCMVideoCodecType_HEVC,
      (__bridge CFDictionaryRef)spec, NULL, NULL, cb, NULL, &s);
  L(@"create st=%d sess=%p", (int)st, s);
  if (!s) { fclose(gLog); return; }

  /* EncoderUsage=1 selects the temporal-layer path */
  VTSessionSetProperty(s, (__bridge CFStringRef)@"EncoderUsage", (__bridge CFTypeRef)@1);
  /* 20065 fits, 20066 overruns by one int */
  VTSessionSetProperty(s, (__bridge CFStringRef)@"NumberOfTemporalLayers", (__bridge CFTypeRef)@20066);
  L(@"encoding");
  VTCompressionSessionEncodeFrame(s, pb, kCMTimeZero, kCMTimeInvalid, NULL, NULL, NULL);
  L(@"survived");
  fclose(gLog);
}
@interface AD : UIResponder <UIApplicationDelegate> @property (nonatomic, strong) UIWindow *window; @end
@implementation AD
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
  self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
  UIViewController *v = [UIViewController new];
  v.view.backgroundColor = [UIColor blackColor];
  self.window.rootViewController = v;
  [self.window makeKeyAndVisible];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ run(); });
  return YES;
}
@end
int main(int argc, char **argv) { return UIApplicationMain(argc, argv, nil, NSStringFromClass([AD class])); }
