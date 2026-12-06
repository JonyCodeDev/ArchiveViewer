#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const ZPErrorDomain;

@interface ZPCancellation : NSObject
@property (atomic, readonly, getter=isCancelled) BOOL cancelled;
- (void)cancel;
@end

@interface ZPEntry : NSObject
@property NSInteger index;
@property(copy) NSString *path;
@property uint64_t unpackedSize;
@property uint64_t packedSize;
@property(getter=isDirectory) BOOL directory;
@property(getter=isEncrypted) BOOL encrypted;
@property(getter=isRedirected) BOOL redirected;
@property(getter=isSplit) BOOL split;
@property(nullable, copy) NSDate *modificationDate;
@end

@interface ZPProgress : NSObject
@property(copy) NSString *path;
@property(copy) NSString *phase;
@property uint64_t processedBytes;
@property uint64_t totalBytes;
@property NSInteger completedFiles;
@end

@interface ZPResult : NSObject
@property NSInteger completedFiles;
@property NSInteger skippedFiles;
@end

typedef void (^ZPProgressHandler)(ZPProgress *progress);

@interface ZIPBridge : NSObject
+ (NSString *)version;
+ (NSArray<ZPEntry *> * _Nullable)listURL:(NSURL *)url
                                 password:(NSString * _Nullable)password
                             cancellation:(ZPCancellation *)cancellation
                                    error:(NSError **)error;
+ (ZPResult * _Nullable)extractURL:(NSURL *)url
                        destination:(NSURL *)destination
                            indexes:(NSIndexSet * _Nullable)indexes
                        outputPaths:(NSDictionary<NSNumber *, NSString *> * _Nullable)outputPaths
                           password:(NSString * _Nullable)password
                          overwrite:(NSInteger)overwrite
                   dictionaryLimit:(uint64_t)dictionaryLimit
                       cancellation:(ZPCancellation *)cancellation
                           progress:(ZPProgressHandler _Nullable)progress
                              error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
