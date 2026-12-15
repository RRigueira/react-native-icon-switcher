#import "ISIconSwitcher.h"

#import <UIKit/UIKit.h>

NSString *const ISIconSwitcherErrorDomain = @"com.iconswitcher.IconSwitcher";

@interface ISUIApplicationAlternateIconProvider : NSObject <ISAlternateIconProviding>
@end

@implementation ISUIApplicationAlternateIconProvider

+ (instancetype)shared
{
  static ISUIApplicationAlternateIconProvider *instance;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    instance = [ISUIApplicationAlternateIconProvider new];
  });
  return instance;
}

- (BOOL)supportsAlternateIcons
{
  return UIApplication.sharedApplication.supportsAlternateIcons;
}

- (NSString *)alternateIconName
{
  return UIApplication.sharedApplication.alternateIconName;
}

- (void)setAlternateIconName:(NSString *)iconName
           completionHandler:(void (^)(NSError *_Nullable))completionHandler
{
  [UIApplication.sharedApplication setAlternateIconName:iconName
                                      completionHandler:completionHandler];
}

- (BOOL)isApplicationActive
{
  return UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

- (BOOL)isApplicationInBackground
{
  return UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
}

- (void)performWhenApplicationActive:(void (^)(void))block
{
  // Observer and `block` are both main-thread, so the app cannot become active between the
  // caller's `isApplicationActive` check and this registration.
  __block id token = nil;
  token = [NSNotificationCenter.defaultCenter
      addObserverForName:UIApplicationDidBecomeActiveNotification
                  object:nil
                   queue:NSOperationQueue.mainQueue
              usingBlock:^(NSNotification *_Nonnull note) {
                [NSNotificationCenter.defaultCenter removeObserver:token];
                token = nil;
                block();
              }];
}

@end

// Inactive is transient (cold start, the system alert going away, Control Center).
// Background is not, so those changes fail instead of waiting.
static const NSTimeInterval ISIconSwitcherActiveWaitTimeout = 15;

typedef void (^ISIconChangeTask)(NSError *_Nullable preconditionError, void (^finished)(void));

static NSError *_osRejectedError(NSString *label, NSString *text)
{
  return [NSError
      errorWithDomain:ISIconSwitcherErrorDomain
                 code:ISIconSwitcherErrorCodeOSRejected
             userInfo:@{
               NSLocalizedDescriptionKey : [NSString
                   stringWithFormat:@"[%@:%@] %@", ISIconSwitcherErrorDomain, label, text],
             }];
}

static NSError *_notActiveError(void)
{
  return _osRejectedError(@"not_active",
                          @"The app is not active, so iOS would cancel the icon change.");
}

static NSError *_releasedError(void)
{
  return _osRejectedError(@"released", @"The icon switcher was released.");
}

static id _runOnMain(id (^work)(void))
{
  if ([NSThread isMainThread]) {
    return work();
  }
  __block id result;
  dispatch_sync(dispatch_get_main_queue(), ^{
    result = work();
  });
  return result;
}

@implementation ISIconSwitcher {
  id<ISAlternateIconProviding> _provider;
  NSBundle *_bundle;
  ISMainScheduler _scheduleOnMain;
  // `alternateIconName` does synchronous LaunchServices I/O on the main thread, which can
  // block long enough for the OS watchdog to kill the app. Read it once, then track the
  // updates this module applies. Main thread only.
  NSString *_knownAlternate;
  BOOL _hasKnownAlternate;
  // Icon changes run one at a time. Each starts only while the app is active, because UIKit
  // cancels the change otherwise. Tasks capture the switcher weakly so this array cannot
  // form a retain cycle. Main thread only.
  NSMutableArray<ISIconChangeTask> *_waiting;
  BOOL _running;
}

+ (NSString *)alternateIconPrefix
{
  return @"AppIcon-";
}

+ (NSString *)iconsPlistKey
{
  return @"IconSwitcherIcons";
}

- (instancetype)initWithProvider:(id<ISAlternateIconProviding>)provider
                          bundle:(NSBundle *)bundle
                  scheduleOnMain:(ISMainScheduler)scheduleOnMain
{
  if (self = [super init]) {
    _provider = provider;
    _bundle = bundle;
    _scheduleOnMain = [scheduleOnMain copy];
    _waiting = [NSMutableArray new];
  }
  return self;
}

+ (instancetype)defaultSwitcher
{
  return [[self alloc] initWithProvider:[ISUIApplicationAlternateIconProvider shared]
                                 bundle:NSBundle.mainBundle
                         scheduleOnMain:^(void (^block)(void)) {
                           dispatch_async(dispatch_get_main_queue(), block);
                         }];
}

- (NSArray<NSString *> *)iconNames
{
  id raw = [_bundle objectForInfoDictionaryKey:self.class.iconsPlistKey];
  if ([raw isKindOfClass:[NSArray class]]) {
    NSArray *names = (NSArray *)raw;
    if (names.count > 0) {
      return names;
    }
  }
  return @[ @"default" ];
}

- (BOOL)isSupported
{
  return [_runOnMain(^{
    return @(_provider.supportsAlternateIcons);
  }) boolValue];
}

// Main thread only.
- (NSString *)_currentAlternateName
{
  if (!_hasKnownAlternate) {
    _knownAlternate = [_provider.alternateIconName copy];
    _hasKnownAlternate = YES;
  }
  return _knownAlternate;
}

// Main thread only.
- (void)_rememberAlternateName:(NSString *)alternate known:(BOOL)known
{
  _knownAlternate = known ? [alternate copy] : nil;
  _hasKnownAlternate = known;
}

- (NSString *)currentIconName
{
  return [_runOnMain(^{
    return [self.class iconNameFromAlternateIconName:[self _currentAlternateName]];
  }) copy];
}

- (void)setIconName:(NSString *)name completion:(void (^)(NSError *_Nullable))completion
{
  if (![_runOnMain(^{
        return @(_provider.supportsAlternateIcons);
      }) boolValue]) {
    completion([NSError errorWithDomain:ISIconSwitcherErrorDomain
                                   code:ISIconSwitcherErrorCodeUnsupported
                               userInfo:@{
                                 NSLocalizedDescriptionKey :
                                     @"Alternate app icons are not supported on this device.",
                               }]);
    return;
  }

  if (![self.iconNames containsObject:name]) {
    completion([NSError errorWithDomain:ISIconSwitcherErrorDomain
                                   code:ISIconSwitcherErrorCodeUnknownIcon
                               userInfo:@{
                                 NSLocalizedDescriptionKey :
                                     @"The requested icon name is not bundled in this app.",
                               }]);
    return;
  }

  // Not read here: an earlier queued change may still alter the current icon.
  // Strong `self` for this block only. It is held by the main-queue scheduler until it runs,
  // so a caller that drops the switcher before then still gets `completion`. The queued task
  // captures `self` weakly: the queue must not keep the switcher alive.
  _scheduleOnMain(^{
    __weak ISIconSwitcher *weakSelf = self;
    [self _enqueue:^(NSError *_Nullable preconditionError, void (^finished)(void)) {
      ISIconSwitcher *strongSelf = weakSelf;
      if (strongSelf == nil) {
        completion(_releasedError());
        finished();
        return;
      }
      if (preconditionError != nil) {
        completion(preconditionError);
        finished();
        return;
      }
      [strongSelf _applyIconName:name
                      completion:^(NSError *_Nullable error) {
                        completion(error);
                        finished();
                      }];
    }];
  });
}

// Main thread only.
- (void)_enqueue:(ISIconChangeTask)task
{
  [_waiting addObject:[task copy]];
  [self _drain];
}

// Main thread only.
- (void)_drain
{
  if (_running || _waiting.count == 0) {
    return;
  }
  _running = YES;
  ISIconChangeTask task = _waiting.firstObject;
  [_waiting removeObjectAtIndex:0];

  // UIKit calls the completion of the previous change while the app is still `inactive`, so
  // the next change has to wait for the app to be active again instead of being cancelled.
  // These blocks own the in-flight task. They must not capture this switcher strongly: a
  // caller may release it while the wait is outstanding.
  __weak ISIconSwitcher *weakSelf = self;
  void (^finished)(void) = ^{
    ISIconSwitcher *strongSelf = weakSelf;
    if (strongSelf == nil) {
      return;
    }
    strongSelf->_running = NO;
    [strongSelf _drain];
  };
  void (^start)(void) = ^{
    task(nil, finished);
  };

  // Background does not become active on its own, and waiting would pin every later change.
  if (_provider.isApplicationInBackground) {
    task(_notActiveError(), finished);
    return;
  }
  if (_provider.isApplicationActive) {
    start();
    return;
  }

  __block BOOL settled = NO;
  [_provider performWhenApplicationActive:^{
    if (settled) {
      return;
    }
    settled = YES;
    start();
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ISIconSwitcherActiveWaitTimeout *
                                                            NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   if (settled) {
                     return;
                   }
                   settled = YES;
                   task(_notActiveError(), finished);
                 });
}

// Main thread only, and only while the app is active.
- (void)_applyIconName:(NSString *)name completion:(void (^)(NSError *_Nullable))completion
{
  if ([[self.class iconNameFromAlternateIconName:[self _currentAlternateName]]
          isEqualToString:name]) {
    completion(nil);
    return;
  }

  NSString *targetAlternate = [self.class alternateIconNameFromIconName:name];
  ISMainScheduler scheduleOnMain = _scheduleOnMain;
  id<ISAlternateIconProviding> provider = _provider;
  // The provider holds the completion block until UIKit calls it, so it must not capture this
  // switcher strongly.
  __weak ISIconSwitcher *weakSelf = self;

  [provider setAlternateIconName:targetAlternate
               completionHandler:^(NSError *_Nullable error) {
                 scheduleOnMain(^{
                   if (error != nil) {
                     // The icon did not change, so the remembered value still holds. The
                     // message starts with the underlying domain and code, which JS can match
                     // in any device language.
                     NSString *message = [NSString
                         stringWithFormat:@"[%@:%ld] %@", error.domain, (long)error.code,
                                          error.localizedDescription];
                     completion([NSError errorWithDomain:ISIconSwitcherErrorDomain
                                                    code:ISIconSwitcherErrorCodeOSRejected
                                                userInfo:@{
                                                  NSLocalizedDescriptionKey : message,
                                                }]);
                     return;
                   }

                   // Trust UIKit's success instead of reading the icon back on the main thread.
                   [weakSelf _rememberAlternateName:targetAlternate known:YES];
                   completion(nil);
                 });
               }];
}

+ (NSString *)iconNameFromAlternateIconName:(NSString *)alternate
{
  if (alternate == nil) {
    return @"default";
  }
  NSString *prefix = self.alternateIconPrefix;
  if ([alternate hasPrefix:prefix]) {
    return [alternate substringFromIndex:prefix.length];
  }
  return alternate;
}

+ (NSString *)alternateIconNameFromIconName:(NSString *)name
{
  if ([name isEqualToString:@"default"]) {
    return nil;
  }
  return [self.alternateIconPrefix stringByAppendingString:name];
}

@end
