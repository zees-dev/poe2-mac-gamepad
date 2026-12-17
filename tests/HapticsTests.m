// Delayed controller startup with real Core Haptics patterns and a recording engine.
#import <CoreHaptics/CoreHaptics.h>
#import <GameController/GameController.h>
#include <assert.h>

extern bool PadHaptics(const void *);
extern void PadPlay(const void *, uintptr_t, const float *, size_t, double, bool, float, float);
extern void PadStopEffect(uintptr_t);

@interface RecordingPad : NSObject
@property BOOL playsHapticsOnly, loopEnabled;
@property(strong) RecordingPad *right;
@property double loopEnd;
@property unsigned starts, cancels;
@property(copy) CHHapticCompletionHandler ready;
@property(copy) CHHapticEngineStoppedHandler stoppedHandler;
@property(copy) CHHapticEngineResetHandler resetHandler;
@property(copy) CHHapticAdvancedPatternPlayerCompletionHandler completionHandler;
@end

@implementation RecordingPad
- (id)haptics { return self; }
- (NSSet *)supportedLocalities {
    return [NSSet setWithObjects:GCHapticsLocalityLeftHandle, GCHapticsLocalityRightHandle, nil];
}
- (id)createEngineWithLocality:(NSString *)locality {
    if ([locality isEqual:GCHapticsLocalityRightHandle]) return self.right;
    assert([locality isEqual:GCHapticsLocalityLeftHandle]);
    return self;
}
- (void)startWithCompletionHandler:(CHHapticCompletionHandler)ready { self.ready = ready; }
- (void)stopWithCompletionHandler:(CHHapticCompletionHandler)done { if (done) done(nil); }
- (id)createAdvancedPlayerWithPattern:(CHHapticPattern *)pattern error:(NSError **)error {
    (void)error;
    assert(pattern.duration > 0);
    return self;
}
- (BOOL)startAtTime:(double)time error:(NSError **)error {
    (void)time; (void)error;
    self.starts++;
    return YES;
}
- (BOOL)cancelAndReturnError:(NSError **)error {
    (void)error;
    self.cancels++;
    return YES;
}
@end

int main(void) {
    @autoreleasepool {
        RecordingPad *pad = [RecordingPad new];
        pad.right = [RecordingPad new];
        const void *handle = (__bridge void *)pad;
        const float peaks[] = {0.4f, 0.6f};
        assert(PadHaptics(handle));
        PadPlay(handle, 1, peaks, 1, .02, true, 1, 0);
        PadPlay(handle, 2, peaks, 1, .02, true, 1, 0);
        PadStopEffect(2);
        PadPlay(handle, 3, peaks, 1, .02, false, 1, 0);
        assert(pad.starts == 0);
        pad.right.ready(nil);
        assert(PadHaptics(handle));
        assert(pad.right.starts == 1 && pad.right.loopEnabled && pad.starts == 0);
        pad.ready([NSError errorWithDomain:CoreHapticsErrorDomain
                                     code:CHHapticErrorCodeServerInterrupted userInfo:nil]);
        assert(PadHaptics(handle));
        assert(pad.starts == 0);
        pad.ready(nil);
        assert(PadHaptics(handle));
        assert(pad.starts == 1 && pad.loopEnabled);
        PadStopEffect(1);
        assert(pad.cancels == 1 && pad.right.cancels == 1 && pad.right.starts == 1);
        assert(!PadHaptics(NULL));
    }
    puts("PASS: only the still-active loop starts when the controller is ready");
}
