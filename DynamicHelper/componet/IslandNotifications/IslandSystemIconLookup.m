// Optional private-framework adapter. No cache writes, entitlements, or network
// requests are made by DynamicHelper. Keep all private calls isolated here.
#import "IslandSystemIconLookup.h"
#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// A local declaration supplies ARC ownership conventions for init methods;
// the implementation is still discovered dynamically and ABI-checked.
@protocol DHIconPrivateMethods <NSObject>
- (instancetype)initWithSize:(CGSize)size scale:(CGFloat)scale;
- (instancetype)initWithBundleIdentifier:(NSString *)identifier;
- (instancetype)initWithRemotePlaceholderBundleIdentifier:(NSString *)identifier error:(NSError **)error;
- (instancetype)initWithBundleURL:(NSURL *)url;
- (instancetype)initForRecord:(id)record personaWithAttributes:(nullable id)attributes;
- (instancetype)initWithApplicationIdentity:(id)identity;
- (NSURL *)URL;
- (NSString *)bundleIdentifier;
- (NSString *)representedBundleIdentifier;
@end

static BOOL DHHasMethod(Class cls, SEL selector, const char *encoding) {
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    return method && strcmp(method_getTypeEncoding(method), encoding) == 0;
}

static NSData *DHPNG(id icon, id descriptor, SEL render) {
    if (!icon || !descriptor) return nil;
    CGImageRef image = ((CGImageRef (*)(id, SEL, id))objc_msgSend)(icon, render, descriptor);
    if (!image || CGImageGetWidth(image) < 24 || CGImageGetHeight(image) < 24 ||
        CGImageGetWidth(image) > 512 || CGImageGetHeight(image) > 512) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

// Render a fixed-size bitmap for reliable comparison against generic icons.
static NSData *DHWorkspacePNG(NSImage *image) {
    if (!image) return nil;
    NSRect rect = NSMakeRect(0, 0, 64, 64);
    CGImageRef source = [image CGImageForProposedRect:&rect context:nil hints:nil];
    if (!source) return nil;
    CGColorSpaceRef color = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, 128, 128, 8, 512, color, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(color);
    if (!context) return nil;
    CGContextClearRect(context, CGRectMake(0, 0, 128, 128));
    CGContextDrawImage(context, CGRectMake(0, 0, 128, 128), source);
    CGImageRef bitmap = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (!bitmap) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:bitmap];
    CGImageRelease(bitmap);
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

static NSDictionary<NSString *, NSData *> *DHWorkspacePlaceholderIcons(NSArray<NSString *> *identifiers,
                                                                        NSDictionary<NSString *, NSURL *> *urls) {
    NSMutableDictionary<NSString *, NSData *> *images = [NSMutableDictionary dictionary];
    if (!urls.count) return images;
    @try {
        NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
        NSMutableArray<NSData *> *generic = [NSMutableArray array];
        for (UTType *type in @[UTTypeApplicationBundle, UTTypeFolder, UTTypeItem, UTTypeData]) {
            NSData *png = DHWorkspacePNG([workspace iconForContentType:type]);
            if (png) [generic addObject:png];
        }
        NSData *missing = DHWorkspacePNG([workspace iconForFile:@"/nonexistent-DynamicHelper-icon-probe.app"]);
        if (missing) [generic addObject:missing];
        if (!generic.count || !missing) return images;
        for (NSString *identifier in identifiers) {
            NSURL *url = urls[identifier];
            if (!url.isFileURL) continue;
            @try {
                NSData *png = DHWorkspacePNG([workspace iconForFile:url.path]);
                if (png && ![generic containsObject:png]) images[identifier] = png;
            } @catch (NSException *exception) {
                continue;
            }
        }
    } @catch (NSException *exception) {
        // Optional public API: fall back to IconServices below.
    }
    NSLog(@"[DH-REMOTE-ICON] NSWorkspace 圖示 %lu/%lu", (unsigned long)images.count, (unsigned long)urls.count);
    return images;
}

NSDictionary<NSString *, NSURL *> *DHRemoteNotificationPlaceholderURLs(NSArray<NSString *> *identifiers) {
    NSMutableDictionary<NSString *, NSURL *> *urls = [NSMutableDictionary dictionary];
    if (!identifiers.count) return urls;
    Class recordClass = NSClassFromString(@"LSApplicationRecord");
    SEL lookup = NSSelectorFromString(@"initWithRemotePlaceholderBundleIdentifier:error:");
    BOOL available = DHHasMethod(recordClass, lookup, "@32@0:8@16^@24") &&
        DHHasMethod(recordClass, @selector(URL), "@16@0:8") &&
        DHHasMethod(recordClass, @selector(bundleIdentifier), "@16@0:8");
    if (!available) {
        NSLog(@"[DH-REMOTE-ICON] 遠端 placeholder 查詢介面不可用");
        return urls;
    }
    NSUInteger records = 0, mismatches = 0;
    NSMutableSet<NSNumber *> *errorCodes = [NSMutableSet set];
    for (NSString *identifier in identifiers) {
        @try {
            NSError *error = nil;
            id<DHIconPrivateMethods> record = [(id<DHIconPrivateMethods>)[recordClass alloc] initWithRemotePlaceholderBundleIdentifier:identifier error:&error];
            if (!record) {
                if (error) [errorCodes addObject:@(error.code)];
                continue;
            }
            records++;
            // Remote placeholder records can have a synthetic bundle ID.
            NSString *represented = [record respondsToSelector:@selector(representedBundleIdentifier)] ?
                [record representedBundleIdentifier] : nil;
            NSString *bundle = [record bundleIdentifier];
            if (![identifier isEqualToString:represented] && ![identifier isEqualToString:bundle]) {
                mismatches++;
                continue;
            }
            NSURL *url = [record URL];
            if (url.isFileURL && [url.pathExtension.lowercaseString isEqualToString:@"app"]) urls[identifier] = url;
        } @catch (NSException *exception) {
            // Unavailable or changed private API: keep the existing UI fallback.
        }
    }
    NSLog(@"[DH-REMOTE-ICON] 遠端 placeholder 記錄 %lu/%lu · URL %lu · ID 不符 %lu · 錯誤碼 %@",
        (unsigned long)records, (unsigned long)identifiers.count, (unsigned long)urls.count,
        (unsigned long)mismatches, errorCodes.allObjects);
    return urls;
}

NSDictionary<NSString *, NSData *> *DHReadSystemNotificationIcons(NSArray<NSString *> *identifiers, NSDictionary<NSString *, NSURL *> *placeholderURLs) {
    @autoreleasepool {
        NSMutableDictionary<NSString *, NSData *> *result = [NSMutableDictionary dictionary];
        if (!identifiers.count) return result;
        [result addEntriesFromDictionary:DHWorkspacePlaceholderIcons(identifiers, placeholderURLs)];
        @try {
            static void *library;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                library = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_LAZY | RTLD_LOCAL);
            });
            if (!library) return result;
            Class descriptorClass = NSClassFromString(@"ISImageDescriptor");
            Class bundleClass = NSClassFromString(@"ISBundleIdentifierIcon");
            Class urlIconClass = NSClassFromString(@"ISBundleIcon");
            Class recordClass = NSClassFromString(@"LSApplicationRecord");
            Class identityClass = NSClassFromString(@"LSApplicationIdentity");
            Class identityIconClass = NSClassFromString(@"ISApplicationIdentityIcon");
            SEL makeDescriptor = NSSelectorFromString(@"initWithSize:scale:");
            SEL makeBundleIcon = NSSelectorFromString(@"initWithBundleIdentifier:");
            SEL makeURLIcon = NSSelectorFromString(@"initWithBundleURL:");
            SEL remoteRecord = NSSelectorFromString(@"initWithRemotePlaceholderBundleIdentifier:error:");
            SEL recordIdentity = NSSelectorFromString(@"initForRecord:personaWithAttributes:");
            SEL makeIdentityIcon = NSSelectorFromString(@"initWithApplicationIdentity:");
            SEL render = NSSelectorFromString(@"CGImageForDescriptor:");
            // Require the exact tested signatures; a future OS may remove or change them.
            if (!DHHasMethod(descriptorClass, makeDescriptor, "@40@0:8{CGSize=dd}16d32")) return result;
            id descriptor = [(id<DHIconPrivateMethods>)[descriptorClass alloc] initWithSize:CGSizeMake(64, 64) scale:1];
            BOOL direct = DHHasMethod(bundleClass, makeBundleIcon, "@24@0:8@16") &&
                          DHHasMethod(bundleClass, render, "^{CGImage=}24@0:8@16");
            BOOL urlLookup = DHHasMethod(urlIconClass, makeURLIcon, "@24@0:8@16") &&
                             DHHasMethod(urlIconClass, render, "^{CGImage=}24@0:8@16");
            BOOL identityLookup = DHHasMethod(recordClass, remoteRecord, "@32@0:8@16^@24") &&
                DHHasMethod(recordClass, @selector(URL), "@16@0:8") &&
                DHHasMethod(recordClass, @selector(bundleIdentifier), "@16@0:8") &&
                DHHasMethod(identityClass, recordIdentity, "@32@0:8@16@24") &&
                DHHasMethod(identityIconClass, makeIdentityIcon, "@24@0:8@16") &&
                DHHasMethod(identityIconClass, render, "^{CGImage=}24@0:8@16");
            NSData *(^query)(NSString *) = ^NSData *(NSString *identifier) {
                @try {
                    id icon = [(id<DHIconPrivateMethods>)[bundleClass alloc] initWithBundleIdentifier:identifier];
                    return DHPNG(icon, descriptor, render);
                } @catch (NSException *exception) {
                    return nil;
                }
            };
            // Compare against a known missing bundle's generic icon.
            NSString *missing = @"org.dynamichelper.invalid-icon-probe";
            NSData *directPlaceholder = direct ? query(missing) : nil;
            NSMutableArray<NSData *> *generic = [NSMutableArray array];
            if (directPlaceholder) [generic addObject:directPlaceholder];
            // Also reject the framework's built-in generic icon, if available.
            Class base = NSClassFromString(@"ISIcon");
            SEL genericSelector = NSSelectorFromString(@"genericApplicationIcon");
            Method factory = base ? class_getClassMethod(base, genericSelector) : NULL;
            if (factory && strcmp(method_getTypeEncoding(factory), "@16@0:8") == 0 &&
                DHHasMethod(base, render, "^{CGImage=}24@0:8@16")) {
                id icon = ((id (*)(id, SEL))objc_msgSend)(base, genericSelector);
                NSData *png = DHPNG(icon, descriptor, render);
                if (png) [generic addObject:png];
            }
            if (!generic.count) return result;
            NSUInteger identityIcons = 0, urlIcons = 0, directIcons = 0;
            for (NSString *identifier in identifiers) {
                if (result[identifier] || identifier.length == 0 || identifier.length > 250 || [identifier isEqualToString:missing]) continue;
                @try {
                    NSData *png = nil;
                    NSURL *url = placeholderURLs[identifier];
                    if (urlLookup && url.isFileURL) {
                        id icon = [(id<DHIconPrivateMethods>)[urlIconClass alloc] initWithBundleURL:url];
                        png = DHPNG(icon, descriptor, render);
                    }
                    if (png && ![generic containsObject:png]) {
                        result[identifier] = png;
                        urlIcons++;
                        continue;
                    }
                    // Unlike the earlier generic identity request, use the
                    // exact remote record, including its registered URL.
                    if (identityLookup && url.isFileURL) {
                        NSError *error = nil;
                        id<DHIconPrivateMethods> record = [(id<DHIconPrivateMethods>)[recordClass alloc] initWithRemotePlaceholderBundleIdentifier:identifier error:&error];
                        if (record && [[record URL] isEqual:url]) {
                            NSString *syntheticID = [record bundleIdentifier];
                            id identity = [(id<DHIconPrivateMethods>)[identityClass alloc] initForRecord:record personaWithAttributes:nil];
                            if (identity) {
                                id icon = [(id<DHIconPrivateMethods>)[identityIconClass alloc] initWithApplicationIdentity:identity];
                                png = DHPNG(icon, descriptor, render);
                            }
                            if (png && ![generic containsObject:png]) {
                                result[identifier] = png;
                                identityIcons++;
                                continue;
                            }
                            if (directPlaceholder && syntheticID.length && ![syntheticID isEqualToString:identifier]) {
                                png = query(syntheticID);
                                if (png && ![generic containsObject:png]) {
                                    result[identifier] = png;
                                    directIcons++;
                                    continue;
                                }
                            }
                        }
                    }
                    png = directPlaceholder ? query(identifier) : nil;
                    if (png && ![generic containsObject:png]) {
                        result[identifier] = png;
                        directIcons++;
                    }
                } @catch (NSException *exception) {
                    continue;
                }
            }
            NSLog(@"[DH-REMOTE-ICON] IconServices URL %lu · record identity %lu · ID %lu",
                  (unsigned long)urlIcons, (unsigned long)identityIcons, (unsigned long)directIcons);
        } @catch (NSException *exception) {
            // Preserve previously resolved icons if a private API fails.
        }
        return result;
    }
}
