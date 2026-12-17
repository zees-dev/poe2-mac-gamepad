// Only a controller can supply the engines. Use one per handle where available.
#import <AppKit/AppKit.h>
#import <CoreHaptics/CoreHaptics.h>
#import <GameController/GameController.h>
#include <stdatomic.h>
#include <time.h>

typedef id<CHHapticAdvancedPatternPlayer> Player;
@interface PGHapticLoop : NSObject
@property(nonatomic, strong) NSArray<CHHapticEvent *> *events;
@property(nonatomic, strong) CHHapticDynamicParameter *gain;
@end
@implementation PGHapticLoop
@end

typedef struct {
    NSMutableDictionary<NSNumber *, PGHapticLoop *> *pending;
    CHHapticEngine *engine;
    NSMutableDictionary<NSNumber *, Player> *players;
    uint64_t generation, startedAt;
    _Atomic uint64_t ready;
    unsigned retries;
    bool restart;
} Channel;

static __weak GCController *pad; // Pad.m retains connected devices
static Channel channels[2];
static bool stereo;

static void OnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static void Cancel(Channel *ch, NSNumber *key) {
    [ch->pending removeObjectForKey:key];
    Player player = ch->players[key];
    [ch->players removeObjectForKey:key];
    [player cancelAndReturnError:nil];
}

static void Clear(Channel *ch, bool keepPending) {
    if (!keepPending) [ch->pending removeAllObjects];
    for (NSNumber *key in ch->players.allKeys) Cancel(ch, key);
}

// Only the ready token is shared. A late callback must never affect a new pad.
static void Stopped(Channel *ch, uint64_t token, bool permanent) {
    uint64_t expected = token;
    atomic_compare_exchange_strong(&ch->ready, &expected, 0);
    OnMain(^{
        if (token != ch->generation) return;
        ch->generation++;
        ch->ready = 0;
        if (ch->startedAt && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - ch->startedAt >= 5 * NSEC_PER_SEC)
            ch->retries = 0;
        ch->restart = !permanent && ch->retries < 3;
        // A retry on the same controller can still fulfill a pending loop.
        Clear(ch, ch->restart);
        if (!ch->restart) ch->engine = nil;
    });
}

static void PlaybackError(Channel *ch, uint64_t token, NSError *error) {
    if ([error.domain isEqualToString:CoreHapticsErrorDomain] &&
        (error.code == CHHapticErrorCodeEngineNotRunning ||
         error.code == CHHapticErrorCodeServerInterrupted ||
         error.code == CHHapticErrorCodeInvalidPatternPlayer))
        Stopped(ch, token, false);
}

static void Start(Channel *ch) {
    uint64_t token = ++ch->generation;
    ch->startedAt = 0;
    ch->restart = false;
    ch->engine.stoppedHandler = ^(CHHapticEngineStoppedReason reason) {
        Stopped(ch, token, reason == CHHapticEngineStoppedReasonGameControllerDisconnect ||
                           reason == CHHapticEngineStoppedReasonEngineDestroyed);
    };
    ch->engine.resetHandler = ^{ Stopped(ch, token, false); };
    [ch->engine startWithCompletionHandler:^(NSError *error) {
        OnMain(^{
            if (ch->generation != token) return;
            if (error) {
                bool interrupted = [error.domain isEqualToString:CoreHapticsErrorDomain] &&
                                   error.code == CHHapticErrorCodeServerInterrupted;
                Stopped(ch, token, !interrupted);
                return;
            }
            ch->startedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            ch->ready = token;
        });
    }];
}

static void PlayChannel(Channel *ch, NSNumber *event, NSArray *events,
                        CHHapticDynamicParameter *gain, bool looping) {
    uint64_t token = ch->generation;
    CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:events
        parameters:@[gain] error:nil];
    if (!pattern) return;
    NSError *error = nil;
    Player player = [ch->engine createAdvancedPlayerWithPattern:pattern error:&error];
    if (!player || ch->ready != token) {
        PlaybackError(ch, token, error);
        return;
    }
    player.loopEnabled = looping;
    if (looping) player.loopEnd = pattern.duration;
    __weak Player current = player;
    player.completionHandler = ^(NSError *failure) {
        OnMain(^{
            if (token != ch->generation || !current || ch->players[event] != current) return;
            [ch->players removeObjectForKey:event];
            PlaybackError(ch, token, failure);
        });
    };
    ch->players[event] = player;
    if ([player startAtTime:CHHapticTimeImmediate error:&error]) ch->retries = 0;
    else {
        [ch->players removeObjectForKey:event];
        PlaybackError(ch, token, error);
    }
}

bool PadHaptics(const void *controller) {
    GCController *next = (__bridge GCController *)controller;
    if (next != pad || (!next && (channels[0].engine || channels[1].engine))) {
        for (Channel *ch = channels; ch < channels + 2; ch++) {
            ch->generation++;
            ch->ready = 0;
            Clear(ch, false);
            [ch->engine stopWithCompletionHandler:nil];
            ch->engine = nil;
        }
        pad = next;
        GCDeviceHaptics *haptics = next.haptics;
        NSSet *supported = haptics.supportedLocalities;
        if ([supported containsObject:GCHapticsLocalityLeftHandle] &&
            [supported containsObject:GCHapticsLocalityRightHandle]) {
            channels[0].engine = [haptics createEngineWithLocality:GCHapticsLocalityLeftHandle];
            channels[1].engine = [haptics createEngineWithLocality:GCHapticsLocalityRightHandle];
        }
        stereo = channels[0].engine && channels[1].engine;
        if (!stereo) {
            channels[0].engine = [haptics createEngineWithLocality:GCHapticsLocalityDefault];
            channels[1].engine = nil;
        }
        for (Channel *ch = channels; ch < channels + 2; ch++) {
            ch->retries = 0;
            ch->restart = ch->engine != nil;
            ch->engine.playsHapticsOnly = YES;
            if (ch->engine && !ch->players) ch->players = [NSMutableDictionary dictionary];
        }
    } else {
        for (Channel *ch = channels; ch < channels + 2; ch++)
            if (ch->restart) ch->retries++;
    }
    for (Channel *ch = channels; ch < channels + 2; ch++)
        if (ch->restart) Start(ch);
    for (Channel *ch = channels; ch < channels + 2; ch++) {
        if (!ch->pending.count || ch->ready != ch->generation || (NSApp && !NSApp.active)) continue;
        for (NSNumber *event in ch->pending.allKeys) {
            PGHapticLoop *loop = ch->pending[event];
            if (!loop) break;
            PlayChannel(ch, event, loop.events, loop.gain, true);
            if (ch->restart) break;
            [ch->pending removeObjectForKey:event];
        }
    }
    return channels[0].engine || channels[1].engine;
}

static CHHapticDynamicParameter *Gain(int side, float intensity, float pan) {
    float value = fminf(1, fmaxf(0, intensity));
    if (stereo) value *= fminf(1, fmaxf(0, 1 + (side ? pan : -pan)));
    return [[CHHapticDynamicParameter alloc]
        initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:value relativeTime:0];
}

void PadStopEffect(uintptr_t key) {
    if (!NSThread.isMainThread) return;
    for (Channel *ch = channels; ch < channels + 2; ch++) {
        if (key) Cancel(ch, @(key));
        else Clear(ch, false);
    }
}

void PadUpdate(uintptr_t key, float intensity, float pan) {
    if (!NSThread.isMainThread || !pad || (NSApp && !NSApp.active)) return;
    for (int side = 0; side < (stereo ? 2 : 1); side++) {
        Channel *ch = &channels[side];
        if (ch->pending[@(key)]) {
            ch->pending[@(key)].gain = Gain(side, intensity, pan);
            continue;
        }
        Player player = ch->players[@(key)];
        if (!player || ch->ready != ch->generation) continue;
        NSError *error = nil;
        if (![player sendParameters:@[Gain(side, intensity, pan)] atTime:CHHapticTimeImmediate error:&error])
            PlaybackError(ch, ch->generation, error);
    }
}

// Rust lends interleaved unit peaks. Preserve silent intervals and the full loop length.
void PadPlay(const void *controller, uintptr_t key, const float *levels, size_t count,
             double duration, bool looping, float intensity, float pan) {
    if (!NSThread.isMainThread || !controller || controller != (__bridge const void *)pad ||
        (NSApp && !NSApp.active) || !key || !count || !isfinite(intensity) || !isfinite(pan)) return;
    NSNumber *event = @(key);
    for (int side = 0; side < (stereo ? 2 : 1); side++) {
        Channel *ch = &channels[side];
        uint64_t token = ch->generation;
        if (!ch->engine || (ch->ready != token && !looping)) continue;
        Cancel(ch, event);
        NSMutableArray *events = [NSMutableArray arrayWithCapacity:count];
        for (size_t i = 0; i < count; i++) {
            float peak = stereo ? levels[2*i + side] : fmaxf(levels[2*i], levels[2*i + 1]);
            CHHapticEventParameter *level = [[CHHapticEventParameter alloc]
                initWithParameterID:CHHapticEventParameterIDHapticIntensity value:peak];
            [events addObject:[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
                parameters:@[level] relativeTime:duration * i / count duration:duration / count]];
        }
        CHHapticDynamicParameter *gain = Gain(side, intensity, pan);
        if (ch->ready == token) {
            PlayChannel(ch, event, events, gain, looping);
        } else if (looping && token == ch->generation) {
            // A sustained request stays active until stopped. Never replay a missed tap.
            if (!ch->pending) ch->pending = [NSMutableDictionary dictionary];
            PGHapticLoop *loop = [PGHapticLoop new];
            loop.events = events;
            loop.gain = gain;
            ch->pending[event] = loop;
        }
    }
}
