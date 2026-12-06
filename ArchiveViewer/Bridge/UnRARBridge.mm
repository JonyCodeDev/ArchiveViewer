#import "UnRARBridge.h"
#import "ArchiveSafeWriter.h"
#include "../../UnRARBuild/UnRARPlatform.hpp"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wshorten-64-to-32"
#include "rar.hpp"
#pragma clang diagnostic pop
#include <atomic>
#include <mutex>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/attr.h>
#include <copyfile.h>

NSErrorDomain const URErrorDomain = @"ArchiveViewer.UnRAR";
@implementation URCancellation { std::atomic_bool _flag; }
- (instancetype)init { if ((self=[super init])) _flag.store(false); return self; }
- (BOOL)cancelled { return _flag.load(); }
- (void)cancel { _flag.store(true); }
@end
@implementation UREntry
@end
@implementation URProgress
@end
@implementation URResult
@end

namespace {
std::mutex engineMutex; // UnRAR includes process-global error state.
struct Failure { URErrorCode code; NSString *detail; uint64_t required = 0; };
void fail(URErrorCode code, NSString *detail = @"", uint64_t required = 0) { throw Failure{code,detail,required}; }
struct FD {
    int value;
    explicit FD(int v=-1):value(v) {}
    ~FD(){ if(value>=0) close(value); }
    FD(const FD&)=delete; FD& operator=(const FD&)=delete;
};
struct URScopedHandle {
    HANDLE value;
    explicit URScopedHandle(HANDLE v):value(v) {}
    ~URScopedHandle(){ if(value) { try { RARCloseArchive(value); } catch (...) {} } }
};
std::wstring toWide(NSString *s) {
    NSData *data=[s dataUsingEncoding:NSUTF32LittleEndianStringEncoding allowLossyConversion:NO];
    if(!data) fail(URErrorUnsafePath);
    std::wstring result(data.length/sizeof(wchar_t),0);
    if(data.length) memcpy(&result[0],data.bytes,data.length);
    return result;
}
NSString *stringW(const wchar_t *s) {
    if(!s) return @"";
    NSString *v=[[NSString alloc] initWithBytes:s length:wcslen(s)*sizeof(wchar_t) encoding:NSUTF32LittleEndianStringEncoding];
    if(!v) fail(URErrorUnsafePath);
    return v;
}
void bridgeSafeError(NSError *error) { fail((URErrorCode)error.code,error.userInfo[@"detail"] ?: @""); }
NSArray<NSString *> *components(NSString *path) {
    NSError *error=nil;NSArray *parts=ASValidatedComponents(path,&error);if(!parts) bridgeSafeError(error);return parts;
}
NSString *key(NSString *path) { return ASCanonicalPathKey(path); }
void posixFail(NSString *path) { fail(errno==ENOSPC || errno==EDQUOT ? URErrorDiskFull : (errno==ELOOP || errno==ENOTDIR ? URErrorUnsafePath : URErrorWrite),path); }
void checkCancel(URCancellation *c) { if(c.cancelled) fail(URErrorCancelled); }
struct Context {
    URCancellation *cancel;
    NSString *password;
    URProgressHandler progress;
    NSString *path = @"";
    NSString *phase = @"extract";
    NSString *missing = nil;
    bool needsPassword = false;
    uint64_t limit = 1ULL<<30;
    uint64_t required = 0;
    uint64_t processed = 0;
    uint64_t total = 0;
    NSInteger completed = 0;
    double lastReport = 0;
    void report(bool force=false) {
        double now=NSDate.timeIntervalSinceReferenceDate;
        if(!progress || (!force && now-lastReport<0.08)) return;
        lastReport=now;
        URProgress *p=[URProgress new];p.path=path;p.phase=phase;p.processedBytes=processed;p.totalBytes=total;p.completedFiles=completed;
        progress(p);
    }
};
int CALLBACK callback(UINT msg, LPARAM user, LPARAM p1, LPARAM p2) {
    Context &c=*reinterpret_cast<Context *>(user);
    @autoreleasepool {
        try {
            if(c.cancel.cancelled) return -1;
            switch(msg) {
                case UCM_NEEDPASSWORDW: {
                    if(c.password==nil) { c.needsPassword=true;return -1; }
                    auto pw=toWide(c.password);
                    if(pw.size()+1>(size_t)p2) { std::fill(pw.begin(),pw.end(),0);return -1; }
                    memcpy((void *)p1,pw.c_str(),(pw.size()+1)*sizeof(wchar_t));std::fill(pw.begin(),pw.end(),0);return 1;
                }
                case UCM_NEEDPASSWORD: {
                    if(c.password==nil) { c.needsPassword=true;return -1; }
                    NSData *pw=[c.password dataUsingEncoding:NSUTF8StringEncoding];
                    if(pw.length+1>(size_t)p2) return -1;
                    memcpy((void *)p1,pw.bytes,pw.length);((char *)p1)[pw.length]=0;return 1;
                }
                case UCM_CHANGEVOLUMEW:
                case UCM_CHANGEVOLUME:
                    if(p2==RAR_VOL_ASK) { c.missing=msg==UCM_CHANGEVOLUMEW ? stringW((wchar_t *)p1) : [NSString stringWithUTF8String:(char *)p1];return -1; }
                    return 1;
                case UCM_LARGEDICT:
                    c.required=(uint64_t)p1*1024;return c.required<=c.limit ? 1 : -1;
                case UCM_PROCESSDATA:
                    if([c.phase isEqual:@"extract"]) c.processed+=(uint64_t)p2;
                    c.report();return 1;
                default:return 1;
            }
        } catch (...) { return -1; }
    }
}
void check(int code,Context &c) {
    checkCancel(c.cancel);
    if(code==ERAR_SUCCESS) return;
    if(c.missing) fail(URErrorMissingVolume,c.missing);
    if(c.needsPassword || code==ERAR_MISSING_PASSWORD) fail(URErrorPasswordRequired);
    if(code==ERAR_BAD_PASSWORD) fail(URErrorWrongPassword);
    if(code==ERAR_LARGE_DICT) fail(URErrorDictionary,@"",c.required);
    switch(code) {
        case ERAR_BAD_DATA:fail(URErrorCorrupt,c.path);
        case ERAR_BAD_ARCHIVE:case ERAR_UNKNOWN_FORMAT:fail(URErrorInvalid);
        case ERAR_NO_MEMORY:fail(URErrorMemory);
        case ERAR_EOPEN:fail(URErrorOpen);
        case ERAR_EREAD:fail(URErrorRead,c.path);
        case ERAR_EWRITE:case ERAR_ECREATE:case ERAR_ECLOSE:posixFail(c.path);
        default:fail(URErrorUnknown,[NSString stringWithFormat:@"UnRAR %d",code]);
    }
}
HANDLE openArchive(NSURL *url, unsigned mode, Context &c, unsigned *flags=nullptr) {
    checkCancel(c.cancel);
    auto path=toWide(url.path);RAROpenArchiveDataEx data{};
    data.ArcNameW=&path[0];data.OpenMode=mode;data.Callback=callback;data.UserData=(LPARAM)&c;
    HANDLE h=RAROpenArchiveEx(&data);
    if(!h) { check(data.OpenResult,c);fail(URErrorOpen); }
    if(flags) *flags=data.Flags;
    return h;
}
struct Header {
    RARHeaderDataEx data{};
    std::vector<wchar_t> name;
    Header():name(65536,0) { data.FileNameEx=name.data();data.FileNameExSize=(unsigned)name.size(); }
};
UREntry *entry(Header &h,NSInteger index) {
    UREntry *e=[UREntry new];e.index=index;e.path=stringW(h.name.data());
    e.unpackedSize=((uint64_t)h.data.UnpSizeHigh<<32)|h.data.UnpSize;
    e.packedSize=((uint64_t)h.data.PackSizeHigh<<32)|h.data.PackSize;
    e.dictionarySize=(uint64_t)h.data.DictSize*1024;
    e.directory=(h.data.Flags&RHDF_DIRECTORY)!=0;e.encrypted=(h.data.Flags&RHDF_ENCRYPTED)!=0;
    e.solid=(h.data.Flags&RHDF_SOLID)!=0;e.split=(h.data.Flags&(RHDF_SPLITBEFORE|RHDF_SPLITAFTER))!=0;
    e.redirected=h.data.RedirType!=0 || (h.data.HostOS==HOST_UNIX && (h.data.FileAttr&S_IFMT)==S_IFLNK);
    uint64_t time=((uint64_t)h.data.MtimeHigh<<32)|h.data.MtimeLow;
    if(time) e.modificationDate=[NSDate dateWithTimeIntervalSince1970:(double)time/10000000.0-11644473600.0];
    return e;
}
NSArray<UREntry *> *list(NSURL *url,Context &c) {
    unsigned flags=0;URScopedHandle h(openArchive(url,RAR_OM_LIST,c,&flags));
    if((flags&ROADF_VOLUME) && !(flags&ROADF_FIRSTVOLUME)) fail(URErrorMissingVolume,@"first volume");
    NSMutableArray *out=[NSMutableArray array];
    while(true) {
        checkCancel(c.cancel);Header header;int code=RARReadHeaderEx(h.value,&header.data);
        if(code==ERAR_END_ARCHIVE) break;check(code,c);
        UREntry *e=entry(header,out.count);[out addObject:e];
        check(RARProcessFileW(h.value,RAR_SKIP,nullptr,nullptr),c);
    }
    return out;
}
// Shared writer opens every component relative to a held descriptor and never follows archive-controlled links.
int walk(int parent,NSArray<NSString *> *parts,bool create) {
    NSError *error=nil;int result=ASWalkDirectory(parent,parts,create,&error);if(result<0 && error) bridgeSafeError(error);return result;
}
int openRoot(NSURL *url,bool create) {
    NSError *error=nil;int result=ASOpenRootDirectory(url,create,&error);if(result<0 && error) bridgeSafeError(error);return result;
}
NSArray *outputComponents(UREntry *e, NSDictionary *paths) {
    components(e.path); // Always validate the original archive path before rebasing.
    if(paths && !paths[@(e.index)]) fail(URErrorInvalid,e.path);
    return components(paths ? paths[@(e.index)] : e.path);
}
void validatePlan(NSArray<UREntry *> *entries,NSIndexSet *indexes,NSDictionary *paths) {
    NSMutableDictionary<NSString *,NSString *> *spellings=[NSMutableDictionary dictionary];
    NSMutableSet *files=[NSMutableSet set],*leaves=[NSMutableSet set];
    for(UREntry *e in entries) {
        if(indexes && ![indexes containsIndex:e.index]) continue;
        NSArray *parts=outputComponents(e,paths);
        if(e.redirected) fail(URErrorUnsupportedLink,e.path);
        NSString *prefix=@"";
        for(NSUInteger i=0;i<parts.count;i++) {
            prefix=prefix.length ? [prefix stringByAppendingFormat:@"/%@",parts[i]] : parts[i];NSString *k=key(prefix);
            if(spellings[k] && ![spellings[k] isEqual:prefix]) fail(URErrorAmbiguousPath,prefix);
            spellings[k]=prefix;
            if([files containsObject:k]) fail(URErrorAmbiguousPath,prefix);
            if(i==parts.count-1) {
                if([leaves containsObject:k]) fail(URErrorAmbiguousPath,prefix);
                [leaves addObject:k];
                if(!e.directory) {
                    for(NSString *other in spellings) if([other hasPrefix:[k stringByAppendingString:@"/"]]) fail(URErrorAmbiguousPath,prefix);
                    [files addObject:k];
                }
            }
        }
    }
}
bool exists(int root,NSArray *parts,BOOL directory) {
    NSError *error=nil;BOOL value=NO;if(!ASOutputExists(root,parts,directory,&value,&error)) bridgeSafeError(error);return value;
}
struct Stage {
    NSString *path;
    Stage() { NSError *error=nil;path=ASCreateTemporaryDirectory(&error);if(!path) bridgeSafeError(error); }
    ~Stage(){ if(path) [NSFileManager.defaultManager removeItemAtPath:path error:nil]; }
};
void publish(NSString *source,int root,NSArray *parts,NSInteger policy,Context &c,NSDate *mtime) {
    NSError *error=nil;
    if(!ASPublishVerifiedFile(source,root,parts,policy,mtime,^BOOL{ return c.cancel.cancelled; },&error)) bridgeSafeError(error);
}
void setError(NSError **error,Failure f,NSInteger completed=0) {
    if(error) *error=[NSError errorWithDomain:URErrorDomain code:f.code userInfo:@{NSLocalizedDescriptionKey:@"Archive operation failed",@"detail":f.detail ?: @"",@"required":@(f.required),@"completed":@(completed)}];
}
}

@implementation URBridge
+ (NSInteger)apiVersion { return RARGetDllVersion(); }
+ (uint64_t)combineLow:(uint32_t)low high:(uint32_t)high { return ((uint64_t)high<<32)|low; }
+ (NSArray<NSString *> *)validatedComponents:(NSString *)path error:(NSError **)error {
    try { return components(path); } catch(Failure f) { setError(error,f); } catch (...) { setError(error,{URErrorUnknown,@""}); }return nil;
}
+ (NSArray<UREntry *> *)listURL:(NSURL *)url password:(NSString *)password cancellation:(URCancellation *)cancellation error:(NSError **)error {
    std::lock_guard<std::mutex> lock(engineMutex);Context c{cancellation,password,nil};
    try { return list(url,c); } catch(Failure f) { setError(error,f); } catch(std::bad_alloc &) { setError(error,{URErrorMemory,@""}); } catch (...) { setError(error,{URErrorUnknown,@""}); }return nil;
}
+ (URResult *)extractURL:(NSURL *)url destination:(NSURL *)destination indexes:(NSIndexSet *)indexes password:(NSString *)password overwrite:(NSInteger)overwrite dictionaryLimit:(uint64_t)dictionaryLimit cancellation:(URCancellation *)cancellation progress:(URProgressHandler)progress error:(NSError **)error {
    return [self extractURL:url destination:destination indexes:indexes outputPaths:nil password:password overwrite:overwrite dictionaryLimit:dictionaryLimit cancellation:cancellation progress:progress error:error];
}
+ (URResult *)extractURL:(NSURL *)url destination:(NSURL *)destination indexes:(NSIndexSet *)indexes outputPaths:(NSDictionary<NSNumber *,NSString *> *)outputPaths password:(NSString *)password overwrite:(NSInteger)overwrite dictionaryLimit:(uint64_t)dictionaryLimit cancellation:(URCancellation *)cancellation progress:(URProgressHandler)progress error:(NSError **)error {
    std::lock_guard<std::mutex> lock(engineMutex);Context c{cancellation,password,progress};c.limit=dictionaryLimit;
    try {
        NSArray<UREntry *> *entries=list(url,c);validatePlan(entries,indexes,outputPaths);
        if(indexes && indexes.lastIndex!=NSNotFound && indexes.lastIndex>=entries.count) fail(URErrorInvalid);
        NSUInteger last=NSNotFound;
        for(UREntry *e in entries) if(!indexes || [indexes containsIndex:e.index]) {last=e.index;if(!e.directory) { if(UINT64_MAX-c.total<e.unpackedSize) fail(URErrorInvalid);c.total+=e.unpackedSize; }}
        URResult *result=[URResult new];if(last==NSNotFound) return result;
        bool solid=false;
        for(UREntry *e in entries) if(e.solid) solid=true;
        for(UREntry *e in entries) if((NSUInteger)e.index<=last && (!indexes || [indexes containsIndex:e.index] || solid) && e.dictionarySize>c.limit) fail(URErrorDictionary,e.path,e.dictionarySize);
        // Preflight without creating directories or modifying existing files.
        FD existingRoot(openRoot(destination,false));
        if(existingRoot.value>=0) for(UREntry *e in entries) if(!indexes || [indexes containsIndex:e.index]) if(exists(existingRoot.value,outputComponents(e,outputPaths),e.directory) && overwrite==0) fail(URErrorConflict,e.path);
        if(existingRoot.value>=0) {
            struct stat sourceInfo{};
            if(stat(url.fileSystemRepresentation,&sourceInfo)<0) fail(URErrorOpen);
            for(UREntry *e in entries) if(!indexes || [indexes containsIndex:e.index]) {
                NSArray *parts=outputComponents(e,outputPaths);
                FD parent(walk(existingRoot.value,[parts subarrayWithRange:NSMakeRange(0,parts.count-1)],false));
                struct stat targetInfo{};
                if(parent.value>=0 && fstatat(parent.value,[parts.lastObject fileSystemRepresentation],&targetInfo,AT_SYMLINK_NOFOLLOW)==0 && sourceInfo.st_dev==targetInfo.st_dev && sourceInfo.st_ino==targetInfo.st_ino) fail(URErrorUnsafePath,e.path);
            }
        }
        FD root(openRoot(destination,true));Stage stage;
        unsigned flags=0;URScopedHandle h(openArchive(url,RAR_OM_EXTRACT,c,&flags));
        for(NSUInteger i=0;i<=last;i++) {
            checkCancel(c.cancel);Header header;check(RARReadHeaderEx(h.value,&header.data),c);
            UREntry *e=entry(header,i);UREntry *expected=entries[i];
            if(![e.path isEqual:expected.path] || e.unpackedSize!=expected.unpackedSize || e.redirected!=expected.redirected) fail(URErrorCorrupt,e.path);
            bool selected=!indexes || [indexes containsIndex:i];
            bool skip=selected && overwrite==2 && exists(root.value,outputComponents(e,outputPaths),e.directory);
            bool dependency=(flags&ROADF_SOLID) && !e.directory;
            if((selected || dependency) && e.dictionarySize>c.limit) fail(URErrorDictionary,e.path,e.dictionarySize);
            c.path=e.path;c.phase=selected && !skip ? @"extract":@"dependency";c.report(true);
            if(!selected || skip) {
                // RAR_TEST emits cancellation callbacks while decoding solid dependencies;
                // RAR_SKIP intentionally suppresses these callbacks in upstream UnRAR.
                check(RARProcessFileW(h.value,dependency ? RAR_TEST:RAR_SKIP,nullptr,nullptr),c);
                if(skip) { result.skippedFiles++;c.total-=e.unpackedSize; }
                continue;
            }
            NSArray *parts=outputComponents(e,outputPaths);
            if(e.directory) {
                FD dir(walk(root.value,parts,true));check(RARProcessFileW(h.value,RAR_SKIP,nullptr,nullptr),c);continue;
            }
            NSString *temp=[stage.path stringByAppendingPathComponent:NSUUID.UUID.UUIDString];auto target=toWide(temp);
            check(RARProcessFileW(h.value,RAR_EXTRACT,nullptr,&target[0]),c);
            struct stat decoded{};
            if(lstat(temp.fileSystemRepresentation,&decoded)<0) posixFail(e.path);
            if(!S_ISREG(decoded.st_mode) || (uint64_t)decoded.st_size!=e.unpackedSize) fail(URErrorCorrupt,e.path);
            c.phase=@"publish";c.report(true);
            publish(temp,root.value,parts,overwrite,c,e.modificationDate);
            [NSFileManager.defaultManager removeItemAtPath:temp error:nil];
            c.completed++;result.completedFiles=c.completed;c.report(true);
        }
        return result;
    } catch(Failure f) { setError(error,f,c.completed); } catch(std::bad_alloc &) { setError(error,{URErrorMemory,@""},c.completed); } catch (...) { setError(error,{URErrorUnknown,@""},c.completed); }return nil;
}
@end
