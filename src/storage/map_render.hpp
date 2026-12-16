#pragma once
#import "storage/analyzer.hpp"

@interface SPMapRenderer : NSObject
- (void)draw:(const std::vector<spiral::Tile> &)tiles
    analyzer:(SPAnalyzer *)app
        clip:(NSRect)clip
       dirty:(NSRect)dirty;
@end
