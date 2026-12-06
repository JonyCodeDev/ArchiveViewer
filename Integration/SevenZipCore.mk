# ArchiveViewer: official 7-Zip Format7zExtract object manifest, with macOS portable support.
# Build from ThirdParty/7zip/CPP/7zip/Bundles/Format7zExtract.
PROG = sevenzip_unused
LOCAL_FLAGS = -DZ7_EXTRACT_ONLY -DZ7_ST -DARCHIVEVIEWER_STRICT_ALIGNMENT -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE $(SANITIZER_FLAGS)
MY_ARCH = -arch arm64 -mmacosx-version-min=$(MACOSX_DEPLOYMENT_TARGET)
USE_CLANG = 1
CC = clang
CXX = clang++
O ?= /private/tmp/archiveviewer-sevenzip-objects
OUT_LIB ?= /private/tmp/libSevenZipCore.a
OBJS = \
  $(O)/CRC.o \
  $(O)/CrcReg.o \
  $(O)/IntToString.o \
  $(O)/MyString.o \
  $(O)/MyVector.o \
  $(O)/NewHandler.o \
  $(O)/Sha256Reg.o \
  $(O)/StringConvert.o \
  $(O)/StringToInt.o \
  $(O)/UTFConvert.o \
  $(O)/Wildcard.o \
  $(O)/PropVariant.o \
  $(O)/Synchronization.o \
  $(O)/System.o \
  $(O)/CreateCoder.o \
  $(O)/CWrappers.o \
  $(O)/InBuffer.o \
  $(O)/FilterCoder.o \
  $(O)/LimitedStreams.o \
  $(O)/MethodId.o \
  $(O)/MethodProps.o \
  $(O)/OutBuffer.o \
  $(O)/ProgressUtils.o \
  $(O)/PropId.o \
  $(O)/StreamBinder.o \
  $(O)/StreamObjects.o \
  $(O)/StreamUtils.o \
  $(O)/VirtThread.o \
  $(O)/ArchiveExports.o \
  $(O)/DllExports2.o \
  $(O)/CoderMixer2.o \
  $(O)/HandlerOut.o \
  $(O)/ItemNameUtils.o \
  $(O)/OutStreamWithCRC.o \
  $(O)/ParseProperties.o \
  $(O)/7zCompressionMode.o \
  $(O)/7zDecode.o \
  $(O)/7zExtract.o \
  $(O)/7zHandler.o \
  $(O)/7zHeader.o \
  $(O)/7zIn.o \
  $(O)/7zProperties.o \
  $(O)/7zRegister.o \
  $(O)/CodecExports.o \
  $(O)/Bcj2Coder.o \
  $(O)/Bcj2Register.o \
  $(O)/BcjCoder.o \
  $(O)/BcjRegister.o \
  $(O)/BitlDecoder.o \
  $(O)/BranchMisc.o \
  $(O)/BranchRegister.o \
  $(O)/ByteSwap.o \
  $(O)/BZip2Crc.o \
  $(O)/BZip2Decoder.o \
  $(O)/BZip2Register.o \
  $(O)/CopyCoder.o \
  $(O)/CopyRegister.o \
  $(O)/DeflateDecoder.o \
  $(O)/DeflateRegister.o \
  $(O)/DeltaFilter.o \
  $(O)/Lzma2Decoder.o \
  $(O)/Lzma2Register.o \
  $(O)/LzmaDecoder.o \
  $(O)/LzmaRegister.o \
  $(O)/LzOutWindow.o \
  $(O)/PpmdDecoder.o \
  $(O)/PpmdRegister.o \
  $(O)/7zAes.o \
  $(O)/7zAesRegister.o \
  $(O)/MyAes.o \
  $(O)/MyAesReg.o \
  $(O)/7zStream.o \
  $(O)/Alloc.o \
  $(O)/Bcj2.o \
  $(O)/Bra.o \
  $(O)/Bra86.o \
  $(O)/BraIA64.o \
  $(O)/CpuArch.o \
  $(O)/Delta.o \
  $(O)/Lzma2Dec.o \
  $(O)/Lzma2DecMt.o \
  $(O)/LzmaDec.o \
  $(O)/MtDec.o \
  $(O)/Ppmd7.o \
  $(O)/Ppmd7Dec.o \
  $(O)/SwapBytes.o \
  $(O)/Threads.o \
  $(O)/Aes.o \
  $(O)/AesOpt.o \
  $(O)/7zCrc.o \
  $(O)/7zCrcOpt.o \
  $(O)/Sha256Prepare.o \
  $(O)/Sha256.o \
  $(O)/Sha256Opt.o \
  $(O)/MyWindows.o

.PHONY: archiveviewer
archiveviewer: $(OUT_LIB)

$(OUT_LIB): $(OBJS)
	@mkdir -p "$(dir $@)"
	libtool -static -no_warning_for_no_symbols -o "$@" $(OBJS)

include ../../7zip_gcc.mak
