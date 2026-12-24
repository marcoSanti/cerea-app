// For CI only: adds a 2x (HiDPI) virtual display and makes it the main one, so the window server
// draws the app's windows at 2x on a runner whose own screen is 1x. Stays up until killed.
// The classes are private CoreGraphics ones; nothing here is part of the app.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue;
@property(retain) NSString *name;
@property unsigned int maxPixelsWide;
@property unsigned int maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property unsigned int serialNum;
@property unsigned int productID;
@property unsigned int vendorID;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property unsigned int hiDPI;
@property(retain) NSArray *modes;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(readonly) CGDirectDisplayID displayID;
@end

int main(void) {
    @autoreleasepool {
        CGVirtualDisplayDescriptor *descriptor = [[CGVirtualDisplayDescriptor alloc] init];
        descriptor.queue = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
        descriptor.name = @"Pictures";
        descriptor.maxPixelsWide = 3200;
        descriptor.maxPixelsHigh = 2000;
        descriptor.sizeInMillimeters = CGSizeMake(340, 212);
        descriptor.productID = 0x1234;
        descriptor.vendorID = 0x3456;
        descriptor.serialNum = 1;
        CGVirtualDisplay *display = [[CGVirtualDisplay alloc] initWithDescriptor:descriptor];
        CGVirtualDisplaySettings *settings = [[CGVirtualDisplaySettings alloc] init];
        settings.hiDPI = 1;
        settings.modes = @[ [[CGVirtualDisplayMode alloc] initWithWidth:1600 height:1000 refreshRate:60] ];
        if (![display applySettings:settings]) {
            NSLog(@"no virtual display");
            return 1;
        }
        [NSThread sleepForTimeInterval:2];
        CGDirectDisplayID old = CGMainDisplayID();
        CGDisplayConfigRef config;
        if (old != display.displayID && CGBeginDisplayConfiguration(&config) == kCGErrorSuccess) {
            CGConfigureDisplayOrigin(config, display.displayID, 0, 0);
            CGConfigureDisplayOrigin(config, old, 1600, 0);
            CGError error = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
            NSLog(@"made main: %d", error);
        }
        NSLog(@"display %u up", display.displayID);
        [NSThread sleepForTimeInterval:1800];
    }
    return 0;
}
