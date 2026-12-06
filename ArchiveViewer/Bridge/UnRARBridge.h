#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSErrorDomain const URErrorDomain;
typedef NS_ENUM(NSInteger, URErrorCode) {
    URErrorInvalid = 1, URErrorCorrupt, URErrorPasswordRequired, URErrorWrongPassword,
    URErrorOpen, URErrorRead, URErrorWrite, URErrorDiskFull, URErrorDictionary,
    URErrorMissingVolume, URErrorCancelled, URErrorUnsafePath, URErrorConflict,
    URErrorUnsupportedLink, URErrorMemory, URErrorUnknown = 17, URErrorAmbiguousPath = 18
};
@interface URCancellation : NSObject
@property(nonatomic, readonly) BOOL cancelled;
- (void)cancel;
@end
@interface UREntry : NSObject
@property(nonatomic) NSInteger index;
@property(nonatomic, copy) NSString *path;
@property(nonatomic) uint64_t unpackedSize;
@property(nonatomic) uint64_t packedSize;
@property(nonatomic) uint64_t dictionarySize;
@property(nonatomic) BOOL directory;
@property(nonatomic) BOOL encrypted;
@property(nonatomic) BOOL split;
@property(nonatomic) BOOL solid;
@property(nonatomic) BOOL redirected;
@property(nonatomic, nullable) NSDate *modificationDate;
@end
@interface URProgress : NSObject
@property(nonatomic, copy) NSString *path;
@property(nonatomic, copy) NSString *phase;
@property(nonatomic) uint64_t processedBytes;
@property(nonatomic) uint64_t totalBytes;
@property(nonatomic) NSInteger completedFiles;
@end
@interface URResult : NSObject
@property(nonatomic) NSInteger completedFiles;
@property(nonatomic) NSInteger skippedFiles;
@end
typedef void (^URProgressHandler)(URProgress *progress);
@interface URBridge : NSObject
+ (NSInteger)apiVersion;
+ (uint64_t)combineLow:(uint32_t)low high:(uint32_t)high;
+ (nullable NSArray<NSString *> *)validatedComponents:(NSString *)path error:(NSError **)error;
+ (nullable NSArray<UREntry *> *)listURL:(NSURL *)url password:(nullable NSString *)password cancellation:(URCancellation *)cancellation error:(NSError **)error;
// nil indexes means all entries. overwrite: 0 = fail on conflicts, 1 = replace, 2 = skip.
+ (nullable URResult *)extractURL:(NSURL *)url destination:(NSURL *)destination indexes:(nullable NSIndexSet *)indexes password:(nullable NSString *)password overwrite:(NSInteger)overwrite dictionaryLimit:(uint64_t)dictionaryLimit cancellation:(URCancellation *)cancellation progress:(URProgressHandler)progress error:(NSError **)error;
+ (nullable URResult *)extractURL:(NSURL *)url destination:(NSURL *)destination indexes:(nullable NSIndexSet *)indexes outputPaths:(nullable NSDictionary<NSNumber *, NSString *> *)outputPaths password:(nullable NSString *)password overwrite:(NSInteger)overwrite dictionaryLimit:(uint64_t)dictionaryLimit cancellation:(URCancellation *)cancellation progress:(URProgressHandler)progress error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
