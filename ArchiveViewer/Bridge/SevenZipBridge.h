#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const SZErrorDomain;

@interface SZCancellation : NSObject
@property (atomic, readonly, getter=isCancelled) BOOL cancelled;
- (void)cancel;
@end

@interface SZEntry : NSObject
@property NSInteger index;
@property(copy) NSString *path;
@property uint64_t unpackedSize;
@property uint64_t packedSize;
@property uint64_t dictionarySize;
@property(getter=isDirectory) BOOL directory;
@property(getter=isEncrypted) BOOL encrypted;
@property(getter=isRedirected) BOOL redirected;
@property(getter=isSolidContinuation) BOOL solidContinuation;
@property(nullable, copy) NSDate *modificationDate;
@end

@interface SZProgress : NSObject
@property(copy) NSString *path;
@property(copy) NSString *phase;
@property uint64_t processedBytes;
@property uint64_t totalBytes;
@property NSInteger completedFiles;
@end

@interface SZResult : NSObject
@property NSInteger completedFiles;
@property NSInteger skippedFiles;
@end

typedef void (^SZProgressHandler)(SZProgress *progress);

@interface SevenZipBridge : NSObject
+ (NSString *)version;
+ (NSArray<SZEntry *> * _Nullable)listURL:(NSURL *)url
                                  password:(NSString * _Nullable)password
                           dictionaryLimit:(uint64_t)dictionaryLimit
                              cancellation:(SZCancellation *)cancellation
                                     error:(NSError **)error;
+ (SZResult * _Nullable)extractURL:(NSURL *)url
                      destination:(NSURL *)destination
                          indexes:(NSIndexSet * _Nullable)indexes
                      outputPaths:(NSDictionary<NSNumber *, NSString *> * _Nullable)outputPaths
                         password:(NSString * _Nullable)password
                        overwrite:(NSInteger)overwrite
                  dictionaryLimit:(uint64_t)dictionaryLimit
                     cancellation:(SZCancellation *)cancellation
                         progress:(SZProgressHandler _Nullable)progress
                            error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
