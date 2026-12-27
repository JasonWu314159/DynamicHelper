// Optional, read-only IconServices lookup. Returns only non-generic PNGs.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
// Query the exact remote placeholder record (macOS 27.4); no enumeration.
NSDictionary<NSString *, NSURL *> *DHRemoteNotificationPlaceholderURLs(NSArray<NSString *> *identifiers);
NSDictionary<NSString *, NSData *> *DHReadSystemNotificationIcons(NSArray<NSString *> *identifiers,
                                                                  NSDictionary<NSString *, NSURL *> *placeholderURLs);
NS_ASSUME_NONNULL_END
