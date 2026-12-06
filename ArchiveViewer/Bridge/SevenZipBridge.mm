#import "SevenZipBridge.h"
#import "ArchiveSafeWriter.h"

#define BOOL Z7_BOOL
#include "CPP/7zip/Archive/7z/7zHandler.h"
#include "CPP/Common/UTFConvert.h"
#include "CPP/Windows/PropVariant.h"
#include "C/7zVersion.h"
#undef BOOL

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <fcntl.h>
#include <limits>
#include <mutex>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

extern "C" void ArchiveViewer7zSetDictionaryLimit(UInt64 limit);
extern "C" UInt64 ArchiveViewer7zDictionaryRequired();

NSErrorDomain const SZErrorDomain = @"ArchiveViewer.SevenZip";

@implementation SZCancellation { std::atomic_bool _cancelled; }
- (instancetype)init { if ((self = [super init])) _cancelled = false; return self; }
- (BOOL)isCancelled { return _cancelled.load(); }
- (void)cancel { _cancelled.store(true); }
@end
@implementation SZEntry @end
@implementation SZProgress @end
@implementation SZResult @end

namespace {
std::mutex sevenZipMutex;

struct Failure {
    NSInteger code;
    __strong NSString *detail;
    UInt64 required;
    Failure(NSInteger value, NSString *message = @"", UInt64 needed = 0)
        : code(value), detail(message ?: @""), required(needed) {}
};

[[noreturn]] void fail(NSInteger code, NSString *detail = @"", UInt64 required = 0) {
    throw Failure(code, detail, required);
}

void checkCancel(SZCancellation *token) {
    if (token.cancelled) fail(11);
}

void safeCheck(BOOL okay, NSError *error) {
    if (!okay) fail(error ? error.code : 7, error.userInfo[@"detail"] ?: @"");
}

NSArray<NSString *> *safeComponents(NSString *path) {
    NSError *error = nil;
    NSArray<NSString *> *parts = ASValidatedComponents(path, &error);
    if (!parts) fail(error ? error.code : 12, error.userInfo[@"detail"] ?: path);
    return parts;
}

NSString *unicodeString(const wchar_t *value) {
    if (!value) return nil;
    AString utf8;
    ConvertUnicodeToUTF8(UString(value), utf8);
    return [NSString stringWithUTF8String:utf8.Ptr()];
}

UString unicodePassword(NSString *password) {
    UString result;
    if (password && !ConvertUTF8ToUnicode(AString(password.UTF8String), result)) fail(1);
    return result;
}

NSArray<NSURL *> *volumeURLs(NSURL *input, BOOL *split) {
    if (!input.fileURL) fail(1, input.path);
    NSString *name = input.lastPathComponent;
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:@"(?i)^(.*\\.7z)\\.(\\d{3,})$"
                                                                            options:0 error:nil];
    NSTextCheckingResult *match = [expression firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
    if (!match) { *split = NO; return @[input]; }
    *split = YES;
    NSString *base = [name substringWithRange:[match rangeAtIndex:1]];
    NSUInteger width = [match rangeAtIndex:2].length;
    NSURL *parent = input.URLByDeletingLastPathComponent;
    NSError *directoryError = nil;
    NSArray<NSURL *> *siblings = [NSFileManager.defaultManager contentsOfDirectoryAtURL:parent
        includingPropertiesForKeys:nil options:0 error:&directoryError];
    if (!siblings) fail(5, directoryError.localizedDescription);
    NSMutableDictionary<NSNumber *, NSURL *> *parts = [NSMutableDictionary dictionary];
    NSUInteger maximum = 0;
    NSString *prefix = [base stringByAppendingString:@"."];
    for (NSURL *candidate in siblings) {
        NSString *candidateName = candidate.lastPathComponent;
        if (![candidateName.lowercaseString hasPrefix:prefix.lowercaseString]) continue;
        NSString *suffix = [candidateName substringFromIndex:prefix.length];
        if (suffix.length != width || [suffix rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) continue;
        NSUInteger number = suffix.integerValue;
        if (number == 0 || number > 10000 || parts[@(number)]) fail(10, candidateName);
        parts[@(number)] = candidate;
        maximum = MAX(maximum, number);
    }
    if (!maximum || !parts[@1]) fail(10, [base stringByAppendingFormat:@".%0*lu", (int)width, 1UL]);
    NSMutableArray<NSURL *> *ordered = [NSMutableArray arrayWithCapacity:maximum];
    for (NSUInteger number = 1; number <= maximum; number++) {
        NSURL *part = parts[@(number)];
        if (!part) fail(10, [base stringByAppendingFormat:@".%0*lu", (int)width, (unsigned long)number]);
        [ordered addObject:part];
    }
    return ordered;
}

struct Volume {
    int fd;
    UInt64 start;
    UInt64 size;
};

struct FileDescriptor {
    int value = -1;
    explicit FileDescriptor(int fd = -1) : value(fd) {}
    ~FileDescriptor() { if (value >= 0) close(value); }
    FileDescriptor(const FileDescriptor &) = delete;
    FileDescriptor &operator=(const FileDescriptor &) = delete;
};

class VolumeInput final : public IInStream, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_2(IInStream, ISequentialInStream)
    Z7_IFACE_COM7_IMP(ISequentialInStream)
    Z7_IFACE_COM7_IMP(IInStream)
    std::vector<Volume> volumes;
    std::vector<struct stat> sourceIdentities;
    UInt64 length = 0;
    UInt64 position = 0;
    __strong SZCancellation *token;
public:
    explicit VolumeInput(NSArray<NSURL *> *urls, SZCancellation *cancellation) : token(cancellation) {
        try {
            for (NSURL *url in urls) {
                FileDescriptor descriptor(open(url.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC));
                if (descriptor.value < 0) fail(errno == ELOOP ? 12 : 5, url.lastPathComponent);
                struct stat info = {};
                if (fstat(descriptor.value, &info) < 0 || !S_ISREG(info.st_mode) || info.st_size < 0)
                    fail(5, url.lastPathComponent);
                UInt64 size = (UInt64)info.st_size;
                if (length > UINT64_MAX - size) fail(1);
                volumes.push_back({descriptor.value, length, size});
                descriptor.value = -1;
                sourceIdentities.push_back(info);
                length += size;
            }
        } catch (...) {
            for (const Volume &volume : volumes) close(volume.fd);
            throw;
        }
    }
    ~VolumeInput() { for (const Volume &volume : volumes) close(volume.fd); }
    UInt64 size() const { return length; }
    const std::vector<struct stat> &identities() const { return sourceIdentities; }
};

Z7_COM7F_IMF(VolumeInput::Read(void *data, UInt32 size, UInt32 *processedSize)) {
    if (processedSize) *processedSize = 0;
    if (token.cancelled) return E_ABORT;
    if (!size || position >= length) return S_OK;
    for (const Volume &volume : volumes) {
        if (position >= volume.start + volume.size) continue;
        UInt64 offset = position - volume.start;
        size_t amount = (size_t)std::min<UInt64>(size, volume.size - offset);
        ssize_t count;
        do { count = pread(volume.fd, data, amount, (off_t)offset); } while (count < 0 && errno == EINTR);
        if (count <= 0) return E_FAIL;
        position += (UInt64)count;
        if (processedSize) *processedSize = (UInt32)count;
        return S_OK;
    }
    return E_FAIL;
}

Z7_COM7F_IMF(VolumeInput::Seek(Int64 offset, UInt32 origin, UInt64 *newPosition)) {
    __int128 base = origin == 0 ? 0 : origin == 1 ? position : origin == 2 ? length : -1;
    __int128 result = base + offset;
    if (base < 0 || result < 0 || result > UINT64_MAX) return E_INVALIDARG;
    position = (UInt64)result;
    if (newPosition) *newPosition = position;
    return S_OK;
}

class OpenCallback final : public IArchiveOpenCallback, public ICryptoGetTextPassword, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_2(IArchiveOpenCallback, ICryptoGetTextPassword)
    UString password;
    bool defined;
    __strong SZCancellation *token;
public:
    bool requested = false;
    OpenCallback(NSString *value, SZCancellation *cancellation)
        : password(unicodePassword(value)), defined(value != nil), token(cancellation) {}
};

Z7_COM7F_IMF(OpenCallback::SetTotal(const UInt64 *, const UInt64 *)) { return token.cancelled ? E_ABORT : S_OK; }
Z7_COM7F_IMF(OpenCallback::SetCompleted(const UInt64 *, const UInt64 *)) { return token.cancelled ? E_ABORT : S_OK; }
Z7_COM7F_IMF(OpenCallback::CryptoGetTextPassword(BSTR *result)) {
    requested = true;
    return defined ? StringToBstr(password.Ptr(), result) : E_ABORT;
}

struct OpenArchive {
    CMyComPtr<IInArchive> handler;
    CMyComPtr<IInStream> stream;
    BOOL split = NO;
    NSArray<NSURL *> *__strong volumes = nil;
    std::vector<struct stat> sourceIdentities;
};

OpenArchive openArchive(NSURL *url, NSString *password, UInt64 dictionaryLimit, SZCancellation *token) {
    checkCancel(token);
    ArchiveViewer7zSetDictionaryLimit(dictionaryLimit);
    OpenArchive result;
    result.volumes = volumeURLs(url, &result.split);
    VolumeInput *input = new VolumeInput(result.volumes, token);
    result.sourceIdentities = input->identities();
    result.stream = input;
    result.handler = new NArchive::N7z::CHandler;
    OpenCallback *callback = new OpenCallback(password, token);
    CMyComPtr<IArchiveOpenCallback> keeper(callback);
    UInt64 searchLimit = 0;
    HRESULT status = result.handler->Open(result.stream, &searchLimit, keeper);
    if (status != S_OK) {
        UInt64 required = ArchiveViewer7zDictionaryRequired();
        if (required > dictionaryLimit) fail(9, url.lastPathComponent, required);
        if (token.cancelled) fail(11);
        if (callback->requested && !password) fail(3, url.lastPathComponent);
        // AES-encrypted headers have no separate password authenticator. A
        // decoding failure can mean either a wrong password or damaged bytes.
        if (callback->requested && password) fail(2, url.lastPathComponent);
        fail(result.split && status == E_FAIL ? 10 : 2, url.lastPathComponent);
    }
    return result;
}

bool boolProperty(IInArchive *handler, UInt32 index, PROPID property) {
    NWindows::NCOM::CPropVariant value;
    if (handler->GetProperty(index, property, &value) != S_OK) fail(2);
    return value.vt == VT_BOOL && VARIANT_BOOLToBool(value.boolVal);
}

UInt64 numberProperty(IInArchive *handler, UInt32 index, PROPID property, BOOL *defined = nullptr) {
    NWindows::NCOM::CPropVariant value;
    if (handler->GetProperty(index, property, &value) != S_OK) fail(2);
    if (defined) *defined = value.vt != VT_EMPTY;
    if (value.vt == VT_UI8) return value.uhVal.QuadPart;
    if (value.vt == VT_UI4) return value.ulVal;
    if (value.vt == VT_EMPTY) return 0;
    fail(2);
}

SZEntry *makeEntry(IInArchive *handler, UInt32 index) {
    NWindows::NCOM::CPropVariant path;
    if (handler->GetProperty(index, kpidPath, &path) != S_OK || path.vt != VT_BSTR) fail(2);
    NSString *name = unicodeString(path.bstrVal);
    if (!name) fail(2);
    SZEntry *entry = [SZEntry new];
    entry.index = index;
    entry.path = name;
    entry.unpackedSize = numberProperty(handler, index, kpidSize);
    BOOL packedDefined = NO;
    entry.packedSize = numberProperty(handler, index, kpidPackSize, &packedDefined);
    entry.solidContinuation = !packedDefined;
    entry.directory = boolProperty(handler, index, kpidIsDir);
    entry.encrypted = boolProperty(handler, index, kpidEncrypted);
    entry.redirected = boolProperty(handler, index, kpidIsAnti);
    BOOL attributesDefined = NO;
    UInt32 attributes = (UInt32)numberProperty(handler, index, kpidAttrib, &attributesDefined);
    if (attributesDefined) {
        // A Windows reparse point can represent a link even without Unix mode bits.
        if (attributes & 0x400U) entry.redirected = YES;
        mode_t kind = (mode_t)((attributes >> 16) & S_IFMT);
        if (kind != 0 && kind != S_IFREG && kind != S_IFDIR) entry.redirected = YES;
    }
    NWindows::NCOM::CPropVariant modified;
    if (handler->GetProperty(index, kpidMTime, &modified) != S_OK) fail(2);
    if (modified.vt == VT_FILETIME) {
        UInt64 ticks = ((UInt64)modified.filetime.dwHighDateTime << 32) | modified.filetime.dwLowDateTime;
        entry.modificationDate = [NSDate dateWithTimeIntervalSince1970:(double)ticks / 10000000.0 - 11644473600.0];
    }
    return entry;
}

NSArray<SZEntry *> *listEntries(OpenArchive &archive, SZCancellation *token) {
    UInt32 count = 0;
    if (archive.handler->GetNumberOfItems(&count) != S_OK) fail(2);
    NSMutableArray<SZEntry *> *items = [NSMutableArray arrayWithCapacity:count];
    for (UInt32 index = 0; index < count; index++) {
        checkCancel(token);
        [items addObject:makeEntry(archive.handler, index)];
    }
    return items;
}

NSArray<NSString *> *outputComponents(SZEntry *entry, NSDictionary<NSNumber *, NSString *> *paths) {
    safeComponents(entry.path);
    NSString *mapped = paths ? paths[@(entry.index)] : entry.path;
    if (!mapped) fail(1, entry.path);
    return safeComponents(mapped);
}

void validatePlan(NSArray<SZEntry *> *entries, NSIndexSet *indexes,
                  NSDictionary<NSNumber *, NSString *> *paths) {
    if (indexes && indexes.lastIndex != NSNotFound && indexes.lastIndex >= entries.count) fail(1);
    NSMutableDictionary<NSString *, NSString *> *spellings = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *files = [NSMutableSet set];
    NSMutableSet<NSString *> *leaves = [NSMutableSet set];
    for (SZEntry *entry in entries) {
        if (indexes && ![indexes containsIndex:entry.index]) continue;
        NSArray<NSString *> *parts = outputComponents(entry, paths);
        if (entry.redirected) fail(14, entry.path);
        NSString *prefix = @"";
        for (NSUInteger position = 0; position < parts.count; position++) {
            prefix = prefix.length ? [prefix stringByAppendingFormat:@"/%@", parts[position]] : parts[position];
            NSString *key = ASCanonicalPathKey(prefix);
            if (spellings[key] && ![spellings[key] isEqualToString:prefix]) fail(18, prefix);
            spellings[key] = prefix;
            if ([files containsObject:key]) fail(18, prefix);
            if (position == parts.count - 1) {
                if ([leaves containsObject:key]) fail(18, prefix);
                [leaves addObject:key];
                if (!entry.directory) {
                    for (NSString *other in spellings)
                        if ([other hasPrefix:[key stringByAppendingString:@"/"]]) fail(18, prefix);
                    [files addObject:key];
                }
            }
        }
    }
}

class ExtractCallback;

class VerifiedOutput final : public ISequentialOutStream, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_1(ISequentialOutStream)
    int fd;
    ExtractCallback *owner;
    UInt64 written = 0;
public:
    VerifiedOutput(int descriptor, ExtractCallback *callback) : fd(descriptor), owner(callback) {}
    ~VerifiedOutput() { if (fd >= 0) close(fd); }
    UInt64 bytes() const { return written; }
    BOOL finish() {
        if (fd < 0) return YES;
        int sync = fsync(fd);
        int closed = close(fd);
        fd = -1;
        return sync == 0 && closed == 0;
    }
};

class ExtractCallback final : public IArchiveExtractCallback, public ICryptoGetTextPassword, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_2(IArchiveExtractCallback, ICryptoGetTextPassword)
    Z7_IFACE_COM7_IMP(IProgress)
    NSArray<SZEntry *> *__strong entries;
    NSIndexSet *__strong indexes;
    NSDictionary<NSNumber *, NSString *> *__strong paths;
    NSString *__strong stageDirectory;
    SZProgressHandler __strong progress;
    SZCancellation *__strong token;
    UString password;
    BOOL passwordDefined;
    NSInteger policy;
    int root;
    BOOL split;
    UInt64 selectedTotal;
    UInt64 processed = 0;
    UInt32 currentIndex = UINT32_MAX;
    BOOL currentSelected = NO;
    BOOL currentSkip = NO;
    BOOL currentDirectory = NO;
    NSString *__strong currentTemporary = nil;
    NSArray<NSString *> *__strong currentParts = nil;
    CMyComPtr<ISequentialOutStream> currentStream;
    VerifiedOutput *currentOutput = nullptr;
    void emit(NSString *phase) {
        if (!progress || currentIndex == UINT32_MAX) return;
        SZProgress *update = [SZProgress new];
        update.path = entries[currentIndex].path;
        update.phase = phase;
        update.processedBytes = processed;
        update.totalBytes = selectedTotal;
        update.completedFiles = completed;
        progress(update);
    }
    void record(NSInteger code, NSString *detail = @"") {
        if (!failureCode) { failureCode = code; failureDetail = detail; }
    }
public:
    NSInteger completed = 0;
    NSInteger skipped = 0;
    NSInteger failureCode = 0;
    NSString *__strong failureDetail = nil;
    BOOL passwordRequested = NO;
    ExtractCallback(NSArray<SZEntry *> *items, NSIndexSet *selection,
                    NSDictionary<NSNumber *,NSString *> *mapping, NSString *stage,
                    int rootFD, NSInteger overwrite, BOOL isSplit, UInt64 total,
                    NSString *passwordValue, SZCancellation *cancellation, SZProgressHandler handler)
        : entries(items), indexes(selection), paths(mapping), stageDirectory(stage),
          progress(handler), token(cancellation), password(unicodePassword(passwordValue)),
          passwordDefined(passwordValue != nil), policy(overwrite), root(rootFD),
          split(isSplit), selectedTotal(total) {}
    void wrote(UInt32 amount) { processed += amount; emit(@"extract"); }
    void writeFailed(int errorNumber) { record(errorNumber == ENOSPC ? 8 : 7, entries[currentIndex].path); }
    BOOL cancelled() const { return token.cancelled; }
};

Z7_COM7F_IMF(VerifiedOutput::Write(const void *data, UInt32 size, UInt32 *processedSize)) {
    if (processedSize) *processedSize = 0;
    if (owner->cancelled()) return E_ABORT;
    const Byte *bytes = (const Byte *)data;
    UInt32 offset = 0;
    while (offset < size) {
        ssize_t count = write(fd, bytes + offset, size - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { owner->writeFailed(errno); return E_ABORT; }
        offset += (UInt32)count;
    }
    written += size;
    if (processedSize) *processedSize = size;
    owner->wrote(size);
    return S_OK;
}

Z7_COM7F_IMF(ExtractCallback::SetTotal(UInt64)) { return token.cancelled ? E_ABORT : S_OK; }
Z7_COM7F_IMF(ExtractCallback::SetCompleted(const UInt64 *)) {
    if (token.cancelled) return E_ABORT;
    if (!currentSelected) emit(@"dependency");
    return S_OK;
}
Z7_COM7F_IMF(ExtractCallback::GetStream(UInt32 index, ISequentialOutStream **output, Int32 mode)) {
    *output = nullptr;
    currentIndex = index;
    currentSelected = (!indexes || [indexes containsIndex:index]) && mode == NArchive::NExtract::NAskMode::kExtract;
    currentSkip = NO;
    currentDirectory = entries[index].directory;
    currentTemporary = nil;
    currentParts = nil;
    currentStream.Release();
    currentOutput = nullptr;
    if (token.cancelled) return E_ABORT;
    if (!currentSelected) { emit(@"dependency"); return S_OK; }
    try {
        currentParts = outputComponents(entries[index], paths);
        NSError *safeError = nil;
        BOOL exists = NO;
        safeCheck(ASOutputExists(root, currentParts, currentDirectory, &exists, &safeError), safeError);
        if (exists && policy == 0) fail(13, entries[index].path);
        if (exists && policy == 2) {
            currentSkip = YES; skipped++; return S_OK;
        }
        if (currentDirectory) {
            int directory = ASWalkDirectory(root, currentParts, YES, &safeError);
            if (directory < 0) fail(safeError ? safeError.code : 7, safeError.userInfo[@"detail"]);
            close(directory);
            return S_OK;
        }
        currentTemporary = [stageDirectory stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        int fd = open(currentTemporary.fileSystemRepresentation,
                      O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) fail(errno == ENOSPC ? 8 : 7, entries[index].path);
        VerifiedOutput *stream = new VerifiedOutput(fd, this);
        currentStream = stream;
        currentOutput = stream;
        CMyComPtr<ISequentialOutStream> local(stream);
        *output = local.Detach();
        emit(@"extract");
        return S_OK;
    } catch (Failure failure) { record(failure.code, failure.detail); return E_ABORT; }
      catch (std::bad_alloc &) { record(15); return E_ABORT; }
      catch (...) { record(17); return E_ABORT; }
}
Z7_COM7F_IMF(ExtractCallback::PrepareOperation(Int32)) { return token.cancelled ? E_ABORT : S_OK; }
Z7_COM7F_IMF(ExtractCallback::SetOperationResult(Int32 operationResult)) {
    if (token.cancelled) return E_ABORT;
    if (failureCode) return E_ABORT;
    if (operationResult != NArchive::NExtract::NOperationResult::kOK) {
        NSInteger code = operationResult == NArchive::NExtract::NOperationResult::kUnsupportedMethod ? 17 :
                         split && operationResult == NArchive::NExtract::NOperationResult::kUnexpectedEnd ? 10 : 2;
        record(code, entries[currentIndex].path);
        return E_ABORT;
    }
    if (!currentSelected || currentSkip || currentDirectory) return S_OK;
    if (!currentOutput || currentOutput->bytes() != entries[currentIndex].unpackedSize) {
        record(2, entries[currentIndex].path); return E_ABORT;
    }
    if (!currentOutput->finish()) { record(errno == ENOSPC ? 8 : 7, entries[currentIndex].path); return E_ABORT; }
    currentStream.Release(); currentOutput = nullptr;
    emit(@"publish");
    NSError *safeError = nil;
    BOOL published = ASPublishVerifiedFile(currentTemporary, root, currentParts, policy,
        entries[currentIndex].modificationDate, ^BOOL { return token.cancelled; }, &safeError);
    if (!published) {
        record(safeError ? safeError.code : 7, safeError.userInfo[@"detail"] ?: entries[currentIndex].path);
        return E_ABORT;
    }
    [NSFileManager.defaultManager removeItemAtPath:currentTemporary error:nil];
    currentTemporary = nil;
    completed++;
    emit(@"extract");
    return S_OK;
}
Z7_COM7F_IMF(ExtractCallback::CryptoGetTextPassword(BSTR *result)) {
    passwordRequested = YES;
    return passwordDefined ? StringToBstr(password.Ptr(), result) : E_ABORT;
}

void setError(NSError **error, Failure failure, NSInteger completed = 0) {
    if (error) *error = [NSError errorWithDomain:SZErrorDomain code:failure.code userInfo:@{
        NSLocalizedDescriptionKey: @"7z operation failed",
        @"detail": failure.detail ?: @"",
        @"required": @(failure.required),
        @"completed": @(completed)
    }];
}
}

@implementation SevenZipBridge
+ (NSString *)version { return @MY_VERSION; }
+ (NSArray<SZEntry *> *)listURL:(NSURL *)url password:(NSString *)password
                dictionaryLimit:(uint64_t)dictionaryLimit cancellation:(SZCancellation *)cancellation
                           error:(NSError **)error {
    std::lock_guard<std::mutex> lock(sevenZipMutex);
    try {
        OpenArchive archive = openArchive(url, password, dictionaryLimit, cancellation);
        return listEntries(archive, cancellation);
    } catch (Failure failure) { setError(error, failure); }
      catch (std::bad_alloc &) { setError(error, Failure(15)); }
      catch (...) { setError(error, Failure(17)); }
    return nil;
}

+ (SZResult *)extractURL:(NSURL *)url destination:(NSURL *)destination indexes:(NSIndexSet *)indexes
             outputPaths:(NSDictionary<NSNumber *,NSString *> *)outputPaths password:(NSString *)password
               overwrite:(NSInteger)overwrite dictionaryLimit:(uint64_t)dictionaryLimit
            cancellation:(SZCancellation *)cancellation progress:(SZProgressHandler)progress
                   error:(NSError **)error {
    std::lock_guard<std::mutex> lock(sevenZipMutex);
    NSInteger completed = 0;
    NSString *stageDirectory = nil;
    try {
        OpenArchive archive = openArchive(url, password, dictionaryLimit, cancellation);
        NSArray<SZEntry *> *entries = listEntries(archive, cancellation);
        validatePlan(entries, indexes, outputPaths);
        UInt64 total = 0;
        std::vector<UInt32> selected;
        selected.reserve(entries.count);
        for (SZEntry *entry in entries) {
            if (indexes && ![indexes containsIndex:entry.index]) continue;
            selected.push_back((UInt32)entry.index);
            if (!entry.directory) {
                if (total > UINT64_MAX - entry.unpackedSize) fail(1);
                total += entry.unpackedSize;
            }
        }
        SZResult *result = [SZResult new];
        if (selected.empty()) return result;

        NSError *safeError = nil;
        FileDescriptor existing(ASOpenRootDirectory(destination, NO, &safeError));
        if (existing.value < 0 && safeError) fail(safeError.code, safeError.userInfo[@"detail"]);
        if (existing.value >= 0) {
            for (UInt32 index : selected) {
                SZEntry *entry = entries[index];
                NSArray<NSString *> *parts = outputComponents(entry, outputPaths);
                BOOL exists = NO;
                safeError = nil;
                safeCheck(ASOutputExists(existing.value, parts, entry.directory, &exists, &safeError), safeError);
                if (exists && overwrite == 0) fail(13, entry.path);
                int parent = ASWalkDirectory(existing.value,
                    [parts subarrayWithRange:NSMakeRange(0, parts.count - 1)], NO, &safeError);
                if (parent >= 0) {
                    struct stat target = {};
                    if (fstatat(parent, parts.lastObject.fileSystemRepresentation, &target, AT_SYMLINK_NOFOLLOW) == 0) {
                        for (const struct stat &source : archive.sourceIdentities)
                            if (source.st_dev == target.st_dev && source.st_ino == target.st_ino) {
                                close(parent); fail(12, entry.path);
                            }
                    }
                    close(parent);
                } else if (safeError) fail(safeError.code, safeError.userInfo[@"detail"]);
            }
        }
        safeError = nil;
        FileDescriptor root(ASOpenRootDirectory(destination, YES, &safeError));
        if (root.value < 0) fail(safeError ? safeError.code : 7, safeError.userInfo[@"detail"]);
        stageDirectory = ASCreateTemporaryDirectory(&safeError);
        if (!stageDirectory) fail(safeError ? safeError.code : 7, safeError.userInfo[@"detail"]);

        ExtractCallback *callback = new ExtractCallback(entries, indexes, outputPaths, stageDirectory,
            root.value, overwrite, archive.split, total, password, cancellation, progress);
        CMyComPtr<IArchiveExtractCallback> keeper(callback);
        HRESULT status = archive.handler->Extract(selected.data(), (UInt32)selected.size(), 0, keeper);
        completed = callback->completed;
        result.completedFiles = completed;
        result.skippedFiles = callback->skipped;
        if (status != S_OK) {
            UInt64 required = ArchiveViewer7zDictionaryRequired();
            if (required > dictionaryLimit) fail(9, url.lastPathComponent, required);
            if (callback->failureCode) fail(callback->failureCode, callback->failureDetail);
            if (cancellation.cancelled) fail(11);
            if (callback->passwordRequested && !password) fail(3, url.lastPathComponent);
            if (status == E_NOTIMPL) fail(17, url.lastPathComponent);
            fail(archive.split && status == E_FAIL ? 10 : 2, url.lastPathComponent);
        }
        [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        return result;
    } catch (Failure failure) {
        if (stageDirectory) [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        setError(error, failure, completed);
    } catch (std::bad_alloc &) {
        if (stageDirectory) [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        setError(error, Failure(15), completed);
    } catch (...) {
        if (stageDirectory) [NSFileManager.defaultManager removeItemAtPath:stageDirectory error:nil];
        setError(error, Failure(17), completed);
    }
    return nil;
}
@end
