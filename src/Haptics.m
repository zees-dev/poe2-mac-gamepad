// Only a controller can supply the engines. Use one per handle where available.
#import <AppKit/AppKit.h>
#import <CoreHaptics/CoreHaptics.h>
#import <GameController/GameController.h>
#include <stdatomic.h>
#include <time.h>

// macOS 27.3 drops the engine's connection when it loads an advanced player.
// Plain players still work, but cannot loop or report when they finish.
@interface PGEffect : NSObject
@property(nonatomic, strong) NSArray<CHHapticEvent *> *events;
@property(nonatomic, strong) CHHapticDynamicParameter *gain;
@property(nonatomic, strong) id<CHHapticPatternPlayer> player;
@property(nonatomic) uint64_t end;
@property(nonatomic) bool looping;
@end
@implementation PGEffect
@end

typedef struct {
    NSMutableDictionary<NSNumber *, PGEffect *> *pending;
    CHHapticEngine *engine;
    NSMutableDictionary<NSNumber *, PGEffect *> *playing;
    uint64_t generation, startedAt;
    _Atomic uint64_t ready;
    unsigned retries;
    bool restart;
} Channel;

enum { kMaxPlayers = 2 };

// One independent engine pool per player.
typedef struct {
    __weak GCController *pad; // Pad.m retains connected devices
    Channel channels[2];
    bool stereo;
} Slot;

static Slot slots[kMaxPlayers];

static void OnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static void Cancel(Channel *ch, NSNumber *key) {
    [ch->pending removeObjectForKey:key];
    PGEffect *effect = ch->playing[key];
    [ch->playing removeObjectForKey:key];
    [effect.player cancelAndReturnError:nil];
}

static void Clear(Channel *ch, bool keepPending) {
    if (!keepPending) [ch->pending removeAllObjects];
    for (NSNumber *key in ch->playing.allKeys) Cancel(ch, key);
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

static void PlayChannel(Channel *ch, NSNumber *key, PGEffect *effect) {
    uint64_t token = ch->generation;
    CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:effect.events
        parameters:@[effect.gain] error:nil];
    if (!pattern) return;
    NSError *error = nil;
    effect.player = [ch->engine createPlayerWithPattern:pattern error:&error];
    if (!effect.player || ch->ready != token) {
        PlaybackError(ch, token, error);
        return;
    }
    effect.end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(pattern.duration * NSEC_PER_SEC);
    ch->playing[key] = effect;
    if ([effect.player startAtTime:CHHapticTimeImmediate error:&error]) ch->retries = 0;
    else {
        [ch->playing removeObjectForKey:key];
        PlaybackError(ch, token, error);
    }
}

// Each player owns its controller, engines, pending loops and retries.
bool PadHaptics(size_t player, const void *controller) {
    if (player >= kMaxPlayers) return false;
    Slot *s = &slots[player];
    Channel *channels = s->channels;
    GCController *next = (__bridge GCController *)controller;
    if (next != s->pad || (!next && (channels[0].engine || channels[1].engine))) {
        for (Channel *ch = channels; ch < channels + 2; ch++) {
            ch->generation++;
            ch->ready = 0;
            Clear(ch, false);
            [ch->engine stopWithCompletionHandler:nil];
            ch->engine = nil;
        }
        s->pad = next;
        GCDeviceHaptics *haptics = next.haptics;
        NSSet *supported = haptics.supportedLocalities;
        if ([supported containsObject:GCHapticsLocalityLeftHandle] &&
            [supported containsObject:GCHapticsLocalityRightHandle]) {
            channels[0].engine = [haptics createEngineWithLocality:GCHapticsLocalityLeftHandle];
            channels[1].engine = [haptics createEngineWithLocality:GCHapticsLocalityRightHandle];
        }
        s->stereo = channels[0].engine && channels[1].engine;
        if (!s->stereo) {
            channels[0].engine = [haptics createEngineWithLocality:GCHapticsLocalityDefault];
            channels[1].engine = nil;
        }
        for (Channel *ch = channels; ch < channels + 2; ch++) {
            ch->retries = 0;
            ch->restart = ch->engine != nil;
            ch->engine.playsHapticsOnly = YES;
            if (ch->engine && !ch->playing) {
                ch->playing = [NSMutableDictionary dictionary];
                ch->pending = [NSMutableDictionary dictionary];
            }
        }
    } else {
        for (Channel *ch = channels; ch < channels + 2; ch++)
            if (ch->restart) ch->retries++;
    }
    for (Channel *ch = channels; ch < channels + 2; ch++)
        if (ch->restart) Start(ch);
    for (Channel *ch = channels; ch < channels + 2; ch++) {
        if (!ch->engine || ch->ready != ch->generation || (NSApp && !NSApp.active)) continue;
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (NSNumber *key in ch->playing.allKeys) {
            PGEffect *effect = ch->playing[key];
            if (now < effect.end) continue;
            [ch->playing removeObjectForKey:key];
            if (effect.looping) ch->pending[key] = effect;
        }
        for (NSNumber *key in ch->pending.allKeys) {
            PGEffect *loop = ch->pending[key];
            if (!loop) break;
            PlayChannel(ch, key, loop);
            if (ch->restart) break;
            [ch->pending removeObjectForKey:key];
        }
    }
    return channels[0].engine || channels[1].engine;
}

static CHHapticDynamicParameter *Gain(const Slot *s, int side, float intensity, float pan) {
    float value = fminf(1, fmaxf(0, intensity));
    if (s->stereo) value *= fminf(1, fmaxf(0, 1 + (side ? pan : -pan)));
    return [[CHHapticDynamicParameter alloc]
        initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:value relativeTime:0];
}

void PadStopEffect(size_t player, uintptr_t key) {
    if (player >= kMaxPlayers || !NSThread.isMainThread) return;
    Channel *channels = slots[player].channels;
    for (Channel *ch = channels; ch < channels + 2; ch++) {
        if (key) Cancel(ch, @(key));
        else Clear(ch, false);
    }
}

void PadUpdate(size_t player, uintptr_t key, float intensity, float pan) {
    if (player >= kMaxPlayers) return;
    Slot *s = &slots[player];
    if (!NSThread.isMainThread || !s->pad || (NSApp && !NSApp.active)) return;
    for (int side = 0; side < (s->stereo ? 2 : 1); side++) {
        Channel *ch = &s->channels[side];
        PGEffect *effect = ch->pending[@(key)] ?: ch->playing[@(key)];
        if (!effect) continue;
        effect.gain = Gain(s, side, intensity, pan);
        if (ch->pending[@(key)] || ch->ready != ch->generation) continue;
        NSError *error = nil;
        if (![effect.player sendParameters:@[effect.gain] atTime:CHHapticTimeImmediate error:&error])
            PlaybackError(ch, ch->generation, error);
    }
}

// Rust lends interleaved unit peaks. Preserve silent intervals and the full loop length.
void PadPlay(size_t player, const void *controller, uintptr_t key, const float *levels, size_t count,
             double duration, bool looping, float intensity, float pan) {
    if (player >= kMaxPlayers) return;
    Slot *s = &slots[player];
    if (!NSThread.isMainThread || !controller || controller != (__bridge const void *)s->pad ||
        (NSApp && !NSApp.active) || !key || !count || !isfinite(intensity) || !isfinite(pan)) return;
    // Unroll short loops to about a second. Longer patterns take milliseconds to load.
    size_t repeats = looping ? 1 + 49 / count : 1;
    for (int side = 0; side < (s->stereo ? 2 : 1); side++) {
        Channel *ch = &s->channels[side];
        uint64_t token = ch->generation;
        if (!ch->engine || (ch->ready != token && !looping)) continue;
        Cancel(ch, @(key));
        NSMutableArray *events = [NSMutableArray arrayWithCapacity:count * repeats];
        for (size_t i = 0; i < count * repeats; i++) {
            const float *pair = &levels[2 * (i % count)];
            float peak = s->stereo ? pair[side] : fmaxf(pair[0], pair[1]);
            CHHapticEventParameter *level = [[CHHapticEventParameter alloc]
                initWithParameterID:CHHapticEventParameterIDHapticIntensity value:peak];
            [events addObject:[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
                parameters:@[level] relativeTime:duration * i / count duration:duration / count]];
        }
        PGEffect *effect = [PGEffect new];
        effect.events = events;
        effect.gain = Gain(s, side, intensity, pan);
        effect.looping = looping;
        // A sustained request stays active until stopped. Never replay a missed tap.
        if (ch->ready == token) PlayChannel(ch, @(key), effect);
        else if (looping && token == ch->generation) ch->pending[@(key)] = effect;
    }
}
