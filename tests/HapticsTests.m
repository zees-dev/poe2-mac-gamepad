// Delayed controller startup with real Core Haptics patterns and recording engines,
// one stereo pad for player 0 and one mono pad for player 1.
#import <CoreHaptics/CoreHaptics.h>
#import <GameController/GameController.h>
#include <assert.h>
#include <time.h>

extern bool PadHaptics(size_t, const void *);
extern void PadPlay(size_t, const void *, uintptr_t, const float *, size_t, double, bool, float, float);
extern void PadUpdate(size_t, uintptr_t, float, float);
extern void PadStopEffect(size_t, uintptr_t);

// Replaces the system clock for Haptics.m, so a test can reach the end of an effect.
static uint64_t now = NSEC_PER_SEC;
uint64_t clock_gettime_nsec_np(clockid_t clock) { (void)clock; return now; }

@interface RecordingPad : NSObject
@property BOOL playsHapticsOnly, mono;
@property(strong) RecordingPad *right;
@property double duration;
@property float gain;
@property unsigned starts, cancels, updates;
@property(copy) CHHapticCompletionHandler ready;
@property(copy) CHHapticEngineStoppedHandler stoppedHandler;
@property(copy) CHHapticEngineResetHandler resetHandler;
@end

@implementation RecordingPad
- (id)haptics { return self; }
- (NSSet *)supportedLocalities {
    if (self.mono) return [NSSet setWithObject:GCHapticsLocalityDefault];
    return [NSSet setWithObjects:GCHapticsLocalityLeftHandle, GCHapticsLocalityRightHandle, nil];
}
- (id)createEngineWithLocality:(NSString *)locality {
    if ([locality isEqual:GCHapticsLocalityRightHandle]) return self.right;
    assert([locality isEqual:self.mono ? GCHapticsLocalityDefault : GCHapticsLocalityLeftHandle]);
    return self;
}
- (void)startWithCompletionHandler:(CHHapticCompletionHandler)ready { self.ready = ready; }
- (void)stopWithCompletionHandler:(CHHapticCompletionHandler)done { if (done) done(nil); }
// macOS 27.3 rejects advanced players, so only the plain one exists here.
- (id)createPlayerWithPattern:(CHHapticPattern *)pattern error:(NSError **)error {
    NSArray *items = [pattern exportDictionaryAndReturnError:error][CHHapticPatternKeyPattern];
    for (NSDictionary *item in items) {
        NSDictionary *parameter = item[CHHapticPatternKeyParameter];
        if (parameter) self.gain = [parameter[CHHapticPatternKeyParameterValue] floatValue];
    }
    self.duration = pattern.duration;
    return self;
}
- (BOOL)startAtTime:(double)time error:(NSError **)error {
    (void)time; (void)error;
    self.starts++;
    return YES;
}
- (BOOL)sendParameters:(NSArray *)parameters atTime:(double)time error:(NSError **)error {
    (void)parameters; (void)time; (void)error;
    self.updates++;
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
        RecordingPad *a = [RecordingPad new];
        a.right = [RecordingPad new];
        RecordingPad *b = [RecordingPad new];
        b.mono = YES;
        const void *ha = (__bridge void *)a, *hb = (__bridge void *)b;
        const float peaks[] = {0.4f, 0.6f};

        // Out-of-range players are ignored.
        assert(!PadHaptics(2, ha));
        PadPlay(2, ha, 1, peaks, 1, .02, true, 1, 0);
        PadUpdate(2, 1, 1, 0);
        PadStopEffect(2, 0);

        assert(PadHaptics(0, ha));
        assert(PadHaptics(1, hb)); // a mono pad for player 1 keeps player 0 stereo
        // Both players queue loops under the same keys.
        for (size_t p = 0; p < 2; p++) {
            const void *h = p ? hb : ha;
            PadPlay(p, h, 1, peaks, 1, .02, true, 1, 0);
            PadPlay(p, h, 2, peaks, 1, .02, true, 1, 0);
        }
        PadPlay(0, hb, 5, peaks, 1, .02, true, 1, 0); // not player 0's controller
        PadStopEffect(0, 2);                           // only player 0's key 2
        PadPlay(0, ha, 3, peaks, 1, .02, false, 1, 0);
        assert(a.starts == 0 && b.starts == 0);

        a.right.ready(nil);
        b.ready(nil);
        assert(PadHaptics(0, ha) && PadHaptics(1, hb));
        assert(a.right.starts == 1 && a.right.duration > .9 && a.starts == 0);
        assert(b.starts == 2 && b.duration > .9); // both of player 1's loops

        PadUpdate(1, 1, .5f, 0);
        assert(b.updates == 1 && a.updates == 0 && a.right.updates == 0);
        PadPlay(1, hb, 1, peaks, 1, .02, true, 1, 0); // replaces only player 1's key 1
        assert(b.cancels == 1 && b.starts == 3 && a.cancels == 0 && a.right.cancels == 0);

        a.ready([NSError errorWithDomain:CoreHapticsErrorDomain
                                   code:CHHapticErrorCodeServerInterrupted userInfo:nil]);
        assert(PadHaptics(0, ha));
        assert(a.starts == 0);

        // Player 1 disconnects while player 0's loop is still pending.
        assert(!PadHaptics(1, NULL));
        assert(b.cancels == 3 && a.cancels == 0 && a.right.cancels == 0);
        PadStopEffect(1, 1);
        assert(a.cancels == 0 && a.right.cancels == 0);

        a.ready(nil);
        assert(PadHaptics(0, ha));
        assert(a.starts == 1 && a.duration > .9);

        // A finished loop starts again at its latest strength. A finished tap does not.
        PadPlay(0, ha, 3, peaks, 1, .02, false, 1, 0);
        assert(a.starts == 2 && a.duration < .1);
        PadUpdate(0, 1, .25f, 0);
        assert(PadHaptics(0, ha));
        assert(a.starts == 2);
        now += 2 * NSEC_PER_SEC;
        assert(PadHaptics(0, ha));
        assert(a.starts == 3 && a.duration > .9 && a.gain == .25f);
        PadStopEffect(0, 3);
        assert(a.cancels == 0 && a.right.cancels == 0);
        PadStopEffect(0, 1);
        assert(a.cancels == 1 && a.right.cancels == 1 && a.right.starts == 3);
        assert(!PadHaptics(0, NULL));
    }
    puts("PASS: each player's active loops start when its own controller is ready, and repeat until stopped");
}
