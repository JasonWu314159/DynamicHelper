//
//  reader.m
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 06/05/2021.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/storage/NVMe/NVMeSMARTLibExternal.h>
#import "bridge.h"

NSDictionary*AppleSiliconSensors(int32_t page, int32_t usage, int32_t type) {
    NSDictionary* dictionary = @{@"PrimaryUsagePage":@(page),@"PrimaryUsage":@(usage)};
    
    IOHIDEventSystemClientRef system = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (system == NULL) {
        return nil;
    }
    IOHIDEventSystemClientSetMatching(system, (__bridge CFDictionaryRef)dictionary);
    CFArrayRef services = IOHIDEventSystemClientCopyServices(system);
    if (services == nil) {
        CFRelease(system);
        return nil;
    }
    
    NSMutableDictionary*dict = [NSMutableDictionary dictionary];
    for (int i = 0; i < CFArrayGetCount(services); i++) {
        IOHIDServiceClientRef service = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        NSString* name = CFBridgingRelease(IOHIDServiceClientCopyProperty(service, CFSTR("Product")));
        
        IOHIDEventRef event = IOHIDServiceClientCopyEvent(service, type, 0, 0);
        if (event == nil) {
            continue;
        }
        
        if (name && event) {
            double value = IOHIDEventGetFloatValue(event, IOHIDEventFieldBase(type));
            dict[name]=@(value);
        }
        
        CFRelease(event);
    }
    
    CFRelease(services);
    CFRelease(system);
    
    return dict;
}

static double nvme128ToDouble(const uint64_t val[2]) {
    return (double)val[0] + (double)val[1] * 18446744073709551616.0;
}

static NSString *nvmeTrimmedASCIIString(const uint8_t *bytes, size_t maxLen) {
    char buf[64];
    size_t len = maxLen < sizeof(buf) - 1 ? maxLen : sizeof(buf) - 1;
    memcpy(buf, bytes, len);
    buf[len] = '\0';
    NSString *raw = [NSString stringWithCString:buf encoding:NSASCIIStringEncoding];
    if (!raw) return @"";
    return [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSDictionary *ReadAppleNVMeSMARTData(void) {
    CFMutableDictionaryRef match = IOServiceMatching("IOService");
    if (!match) return nil;
    
    CFMutableDictionaryRef propMatch = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        1,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    if (!propMatch) {
        CFRelease(match);
        return nil;
    }
    CFDictionarySetValue(propMatch, CFSTR(kIOPropertyNVMeSMARTCapableKey), kCFBooleanTrue);
    CFDictionarySetValue(match, CFSTR(kIOPropertyMatchKey), propMatch);
    CFRelease(propMatch);
    
    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter);
    if (kr != KERN_SUCCESS || iter == 0) {
        return nil;
    }
    
    NSDictionary *fallbackResult = nil;
    NSDictionary *preferredResult = nil;
    
    io_object_t service = 0;
    while ((service = IOIteratorNext(iter)) != 0) {
        io_name_t className = {0};
        IOObjectGetClass(service, className);
        NSString *classStr = [NSString stringWithUTF8String:className] ?: @"";
        
        IOCFPlugInInterface **plugin = NULL;
        SInt32 score = 0;
        kern_return_t pkr = IOCreatePlugInInterfaceForService(
            service,
            kIONVMeSMARTUserClientTypeID,
            kIOCFPlugInInterfaceID,
            &plugin,
            &score
        );
        
        if (pkr == KERN_SUCCESS && plugin != NULL) {
            IONVMeSMARTInterface **smartIf = NULL;
            HRESULT hr = (*plugin)->QueryInterface(
                plugin,
                CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
                (LPVOID *)&smartIf
            );
            
            if (hr == S_OK && smartIf != NULL) {
                NVMeSMARTData data;
                memset(&data, 0, sizeof(data));
                IOReturn sr = (*smartIf)->SMARTReadData(smartIf, &data);
                
                if (sr == kIOReturnSuccess) {
                    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
                    
                    double tempC = (double)data.TEMPERATURE - 273.15;
                    if (tempC > 0.0 && tempC < 130.0) {
                        entry[@"temperatureC"] = @(tempC);
                    }
                    entry[@"percentageUsed"] = @((NSInteger)data.PERCENTAGE_USED);
                    entry[@"availableSpare"] = @((NSInteger)data.AVAILABLE_SPARE);
                    entry[@"criticalWarning"] = @((NSInteger)data.CRITICAL_WARNING);
                    entry[@"bytesRead"] = @(nvme128ToDouble(data.DATA_UNITS_READ) * 512000.0);
                    entry[@"bytesWritten"] = @(nvme128ToDouble(data.DATA_UNITS_WRITTEN) * 512000.0);
                    entry[@"powerOnHours"] = @(data.POWER_ON_HOURS[0]);
                    entry[@"powerCycles"] = @(data.POWER_CYCLES[0]);
                    entry[@"unsafeShutdowns"] = @(data.UNSAFE_SHUTDOWNS[0]);
                    entry[@"mediaErrors"] = @(data.MEDIA_ERRORS[0]);
                    
                    NVMeIdentifyControllerStruct ident;
                    memset(&ident, 0, sizeof(ident));
                    if ((*smartIf)->GetIdentifyData(smartIf, &ident, 0) == kIOReturnSuccess) {
                        NSString *model = nvmeTrimmedASCIIString(ident.MODEL_NUMBER, kNVMeIdentifyControllerModelNumberLen);
                        NSString *fw = nvmeTrimmedASCIIString(ident.FW_REVISION, kNVMeIdentifyControllerFirmwareRevisionLen);
                        if (model.length > 0) entry[@"model"] = model;
                        if (fw.length > 0) entry[@"firmware"] = fw;
                    }
                    
                    NSString *modelUpper = [(NSString *)entry[@"model"] uppercaseString] ?: @"";
                    BOOL isInternalApple = [classStr containsString:@"Embedded"] || [modelUpper containsString:@"APPLE"];
                    if (isInternalApple) {
                        preferredResult = [entry copy];
                    } else if (!fallbackResult) {
                        fallbackResult = [entry copy];
                    }
                }
                (*smartIf)->Release(smartIf);
            }
            IODestroyPlugInInterface(plugin);
        }
        
        IOObjectRelease(service);
        if (preferredResult != nil) {
            break;
        }
    }
    
    IOObjectRelease(iter);
    return preferredResult ?: fallbackResult;
}
