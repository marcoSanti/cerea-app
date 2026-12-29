// Asks for the app's icon as an alert does, before the app runs: on GitHub's Macs the icon service
// can take minutes over the first one, and an alert waits for it on the main thread.
#import <AppKit/AppKit.h>
int main(int argc, const char **argv) {
    @autoreleasepool {
        alarm(100);
        NSDate *start = [NSDate date];
        for (int i = 1; i < argc; i++) {
            NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:@(argv[i])];
            for (int side = 16; side <= 256; side *= 2) {
                NSRect rect = NSMakeRect(0, 0, side, side);
                [icon CGImageForProposedRect:&rect context:nil hints:nil];
            }
        }
        [NSImage imageNamed:NSImageNameCaution];
        printf("icons ready after %.0f s\n", -start.timeIntervalSinceNow);
    }
}
