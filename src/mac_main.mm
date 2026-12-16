#import "mac.hpp"

int main() {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        App *delegate = [App new];
        app.delegate = delegate;
        [app run];
        (void)delegate.window;
    }
    return 0;
}
