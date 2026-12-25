// Adds "Kindle Drop" to the Share menu. It only passes the file's path to the app.

#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface ShareController : NSViewController
@end

@implementation ShareController

- (void)loadView { self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)]; }

- (void)viewDidAppear {
    [super viewDidAppear];
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray array];
    dispatch_group_t group = dispatch_group_create();
    for (NSExtensionItem *input in self.extensionContext.inputItems) {
        for (NSItemProvider *provider in input.attachments) {
            if (![provider hasItemConformingToTypeIdentifier:UTTypeFileURL.identifier]) continue;
            dispatch_group_enter(group);
            [provider loadItemForTypeIdentifier:UTTypeFileURL.identifier options:nil
                              completionHandler:^(id<NSSecureCoding> value, NSError *error) {
                NSURL *url = nil;
                if ([(id)value isKindOfClass:NSURL.class]) url = (NSURL *)value;
                else if ([(id)value isKindOfClass:NSData.class])
                    url = [NSURL URLWithDataRepresentation:(NSData *)value relativeToURL:nil];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (url.path) [items addObject:[NSURLQueryItem queryItemWithName:@"file" value:url.path]];
                    dispatch_group_leave(group);
                });
            }];
        }
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (items.count) {
            NSURLComponents *link = [NSURLComponents new];
            link.scheme = @"kindledrop";
            link.host = @"send";
            link.queryItems = items;
            [NSWorkspace.sharedWorkspace openURL:link.URL];
        }
        [self.extensionContext completeRequestReturningItems:@[] completionHandler:nil];
    });
}

@end
