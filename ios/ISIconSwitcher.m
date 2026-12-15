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

@end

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

  if ([[self currentIconName] isEqualToString:name]) {
    completion(nil);
    return;
  }

  NSString *targetAlternate = [self.class alternateIconNameFromIconName:name];
  ISMainScheduler scheduleOnMain = _scheduleOnMain;
  id<ISAlternateIconProviding> provider = _provider;
  // The provider holds the completion block until UIKit calls it, so it must not capture this
  // switcher strongly.
  __weak ISIconSwitcher *weakSelf = self;

  scheduleOnMain(^{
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
  });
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
