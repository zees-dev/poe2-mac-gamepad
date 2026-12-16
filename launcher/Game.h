#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

NSString *PGDefaultGamePath(void);
NSString *PGGamePath(NSString *input);
BOOL PGGameIsRunning(void);

// Called off the main thread using a snapshot of the field. Return an
// actionable message on failure, nil on success.
NSString * _Nullable PGCheckGame(NSString *input, NSString * _Nullable * _Nullable resolved);
NSString * _Nullable PGCheckLaunch(NSString *input);
NSString * _Nullable PGLaunchGame(NSString *input);

NS_ASSUME_NONNULL_END
