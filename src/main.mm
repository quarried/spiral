#import "storage/analyzer.hpp"

int main() {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        SPAnalyzer *delegate = [SPAnalyzer new];
        app.delegate = delegate;
        [app run];
        (void)delegate.window;
    }
    return 0;
}
