#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface BonsaiRuntime : NSObject
@property(nonatomic, readonly) BOOL loaded;
@property(nonatomic, readonly) NSString *metrics;
@property(nonatomic, readonly) NSDictionary *lastTimings;
+ (NSString *)memoryReport;
+ (BOOL)repackModel:(NSString *)path output:(NSString *)output progress:(void (^)(double fraction))progress error:(NSError **)error __attribute__((swift_error(none)));
- (BOOL)loadModel:(NSString *)path logPath:(NSString *)logPath error:(NSError **)error __attribute__((swift_error(none)));
- (nullable NSString *)generate:(NSString *)prompt maxTokens:(int)maxTokens update:(void (^)(NSString *text))update error:(NSError **)error __attribute__((swift_error(none)));
- (nullable NSString *)generateVision:(NSString *)prompt imagePaths:(NSArray<NSString *> *)imagePaths projectorPath:(NSString *)projectorPath maxTokens:(int)maxTokens update:(void (^)(NSString *text))update error:(NSError **)error __attribute__((swift_error(none)));
- (void)cancel;
- (void)unload;
@end
NS_ASSUME_NONNULL_END
