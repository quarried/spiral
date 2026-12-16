#import "app/application.hpp"

int main() {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        SPApplication *delegate = [SPApplication new];
        app.delegate = delegate;
        [app run];
        (void)delegate.windows;
    }
    return 0;
}
