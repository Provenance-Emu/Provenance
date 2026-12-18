#import <CoreFoundation/CFPlugInCOM.h>
#import <CoreServices/CoreServices.h>
#import <Foundation/Foundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <stdatomic.h>

typedef struct {
    MDImporterInterfaceStruct *interface;
    atomic_uint references;
} ProvenanceImporter;

static CFUUIDRef factoryID(void) {
    return CFUUIDGetConstantUUIDWithBytes(kCFAllocatorDefault,
        0x42, 0x1F, 0x31, 0xA4, 0x29, 0x53, 0x47, 0x84, 0x8C, 0xA4, 0x63, 0x2D, 0xA4, 0xD0, 0xF0, 0x66);
}

static ULONG retainImporter(void *instance) {
    ProvenanceImporter *importer = instance;
    return atomic_fetch_add(&importer->references, 1) + 1;
}

static ULONG releaseImporter(void *instance) {
    ProvenanceImporter *importer = instance;
    ULONG remaining = atomic_fetch_sub(&importer->references, 1) - 1;
    if (remaining == 0) {
        CFPlugInRemoveInstanceForFactory(factoryID());
        free(importer);
    }
    return remaining;
}

static HRESULT queryInterface(void *instance, REFIID iid, LPVOID *interface) {
    CFUUIDRef identifier = CFUUIDCreateFromUUIDBytes(kCFAllocatorDefault, iid);
    if (!identifier) {
        *interface = NULL;
        return E_OUTOFMEMORY;
    }
    Boolean supported = CFEqual(identifier, kMDImporterInterfaceID) || CFEqual(identifier, IUnknownUUID);
    CFRelease(identifier);
    if (!supported) {
        *interface = NULL;
        return E_NOINTERFACE;
    }
    retainImporter(instance);
    *interface = instance;
    return S_OK;
}

static Boolean importMetadata(__unused void *instance, CFMutableDictionaryRef attributes,
                              CFStringRef contentType, CFStringRef path) {
    @autoreleasepool {
        NSString *identifier = (__bridge NSString *)contentType;
        if (![identifier isEqualToString:@"com.provenance.rom"] && ![identifier hasPrefix:@"com.provenance.rom."]) {
            return false;
        }

        NSString *filename = [(__bridge NSString *)path lastPathComponent];
        NSString *title = filename.stringByDeletingPathExtension;
        if (title.length == 0) {
            return false;
        }

        // The Spotlight worker only needs the file name and declared type. Library
        // metadata is donated separately by the app through Core Spotlight.
        NSString *kind = [UTType typeWithIdentifier:identifier].localizedDescription ?: @"Game ROM";
        NSDictionary *metadata = @{
            (__bridge NSString *)kMDItemTitle: title,
            (__bridge NSString *)kMDItemKind: kind,
            (__bridge NSString *)kMDItemKeywords: @[@"Provenance", @"emulator", @"ROM", kind, identifier],
        };
        [(__bridge NSMutableDictionary *)attributes addEntriesFromDictionary:metadata];
        return true;
    }
}

static MDImporterInterfaceStruct importerInterface = {
    NULL, queryInterface, retainImporter, releaseImporter, importMetadata,
};

__attribute__((visibility("default")))
void *ProvenanceSpotlightImporterFactory(__unused CFAllocatorRef allocator, CFUUIDRef typeID) {
    if (!CFEqual(typeID, kMDImporterTypeID)) {
        return NULL;
    }

    ProvenanceImporter *importer = calloc(1, sizeof(*importer));
    if (!importer) {
        return NULL;
    }
    importer->interface = &importerInterface;
    atomic_init(&importer->references, 1);
    CFPlugInAddInstanceForFactory(factoryID());
    return importer;
}
