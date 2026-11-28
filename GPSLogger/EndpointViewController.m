//
//  EndpointViewController.m
//  GPSLogger
//
//  Created by Aaron Parecki on 10/3/17.
//  Copyright © 2017 Aaron Parecki. All rights reserved.
//

#import "EndpointViewController.h"
#import "GLManager.h"
#import "CustomHeadersViewController.h"

typedef NS_ENUM(NSInteger, EndpointSection) {
    EndpointSectionDestination,
    EndpointSectionURL,
    EndpointSectionAccessToken,
    EndpointSectionCustomHeaders,
    EndpointSectionFiles,
    EndpointSectionDeviceId,
};

@interface EndpointViewController () <UITextFieldDelegate>

// Edits from the custom headers screen are held here until the save button is tapped
@property (strong, nonatomic) NSArray *pendingCustomHeaders;

@property (strong, nonatomic) UITextField *apiEndpointField;
@property (strong, nonatomic) UITextField *accessTokenField;
@property (strong, nonatomic) UITextField *deviceIdField;

// Choosing between a server and iCloud Drive
@property (strong, nonatomic) UISegmentedControl *destinationControl;
@property (strong, nonatomic) UISegmentedControl *fileModeControl;

// The sections shown for the chosen destination, as EndpointSection numbers
@property (strong, nonatomic) NSArray<NSNumber *> *sections;
// Save was tapped with a URL that isn't one
@property (nonatomic) BOOL urlIsInvalid;

@end

@implementation EndpointViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    GLManager *manager = [GLManager sharedManager];
    self.pendingCustomHeaders = [manager customHeaders];

    // Pushed from Settings. Going back without tapping Save leaves the settings as they were.
    self.title = @"Server URL";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                                                                                            target:self
                                                                                            action:@selector(saveButtonWasTapped:)];

    self.destinationControl = [[UISegmentedControl alloc] initWithItems:@[@"Server", @"iCloud Drive"]];
    [self.destinationControl addTarget:self action:@selector(destinationWasChanged:) forControlEvents:UIControlEventValueChanged];
    self.destinationControl.selectedSegmentIndex = manager.savesToICloudDrive ? 1 : 0;

    self.fileModeControl = [[UISegmentedControl alloc] initWithItems:@[@"One per day", @"Trips only"]];
    [self.fileModeControl addTarget:self action:@selector(fileModeWasChanged:) forControlEvents:UIControlEventValueChanged];
    self.fileModeControl.selectedSegmentIndex = (manager.cloudFileMode == GLCloudFileModeTrips) ? 1 : 0;

    self.apiEndpointField = [self textFieldWithPlaceholder:@"https://example.com/api"];
    self.apiEndpointField.keyboardType = UIKeyboardTypeURL;
    self.apiEndpointField.textContentType = UITextContentTypeURL;
    self.apiEndpointField.text = manager.apiEndpointURL;

    self.accessTokenField = [self textFieldWithPlaceholder:@"recommended"];
    self.accessTokenField.textContentType = UITextContentTypePassword;
    self.accessTokenField.text = manager.apiAccessToken;

    self.deviceIdField = [self textFieldWithPlaceholder:@"optional"];
    self.deviceIdField.text = manager.deviceId;

    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    // Check iCloud Drive again when coming back from the Settings app
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateVisibleFields) name:UISceneDidActivateNotification object:nil];

    [self updateVisibleFields];
}

- (UITextField *)textFieldWithPlaceholder:(NSString *)placeholder {
    UITextField *field = [[UITextField alloc] init];
    field.placeholder = placeholder;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory = YES;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.spellCheckingType = UITextSpellCheckingTypeNo;
    field.smartDashesType = UITextSmartDashesTypeNo;
    field.smartQuotesType = UITextSmartQuotesTypeNo;
    field.returnKeyType = UIReturnKeyDone;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.delegate = self;
    return field;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (BOOL)iCloudDriveSelected {
    return self.destinationControl.selectedSegmentIndex == 1;
}

- (void)destinationWasChanged:(UISegmentedControl *)sender {
    [self.view endEditing:YES];
    [self updateVisibleFields];
}

- (void)fileModeWasChanged:(UISegmentedControl *)sender {
    [self updateVisibleFields];
}

// The server fields only apply when sending to a server. The device ID applies to both.
- (void)updateVisibleFields {
    if ([self iCloudDriveSelected]) {
        self.sections = @[@(EndpointSectionDestination), @(EndpointSectionFiles), @(EndpointSectionDeviceId)];
    } else {
        self.sections = @[@(EndpointSectionDestination), @(EndpointSectionURL), @(EndpointSectionAccessToken),
                          @(EndpointSectionCustomHeaders), @(EndpointSectionDeviceId)];
    }
    [self.tableView reloadData];
}

#pragma mark - Saving

- (void)saveButtonWasTapped:(id)sender {
    [self.view endEditing:YES];
    GLManager *manager = [GLManager sharedManager];

    if ([self iCloudDriveSelected]) {
        // The server settings are kept, so switching back to the server restores them
        [manager saveNewDeviceId:self.deviceIdField.text];
        manager.savesToICloudDrive = YES;
        manager.cloudFileMode = (self.fileModeControl.selectedSegmentIndex == 1) ? GLCloudFileModeTrips : GLCloudFileModeDaily;
        [self finishSaving];
        return;
    }

    NSString *endpoint = self.apiEndpointField.text ?: @"";
    NSURL *newURL = [NSURL URLWithString:endpoint];
    BOOL valid = newURL != nil && ([newURL.scheme isEqualToString:@"https"] || [newURL.scheme isEqualToString:@"http"]);
    if (!valid && endpoint.length > 0) {
        self.urlIsInvalid = YES;
        [self.tableView reloadData];
        return;
    }

    manager.savesToICloudDrive = NO;
    [manager saveNewDeviceId:self.deviceIdField.text];
    if (endpoint.length > 0) {
        [manager saveNewAPIEndpoint:endpoint andAccessToken:self.accessTokenField.text];
    } else {
        [manager saveNewAPIEndpoint:nil andAccessToken:nil];
    }
    [manager saveCustomHeaders:self.pendingCustomHeaders];
    [self finishSaving];
}

- (void)finishSaving {
    [[NSNotificationCenter defaultCenter] postNotificationName:GLSettingsChangedNotification object:self];
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)showCustomHeaders {
    CustomHeadersViewController *vc = [[CustomHeadersViewController alloc] initWithStyle:UITableViewStylePlain];
    vc.initialHeaders = self.pendingCustomHeaders;
    __weak EndpointViewController *weakSelf = self;
    vc.completionHandler = ^(NSArray *headers) {
        weakSelf.pendingCustomHeaders = headers;
        [weakSelf.tableView reloadData];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Table

- (EndpointSection)sectionAtIndex:(NSInteger)index {
    return (EndpointSection)self.sections[index].integerValue;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self sectionAtIndex:section]) {
        case EndpointSectionDestination: return @"Destination";
        case EndpointSectionURL: return @"Receiver Endpoint URL";
        case EndpointSectionAccessToken: return @"Access Token";
        case EndpointSectionCustomHeaders: return nil;
        case EndpointSectionFiles: return @"Files";
        case EndpointSectionDeviceId: return @"Device ID";
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch ([self sectionAtIndex:section]) {
        case EndpointSectionDestination:
            if ([self iCloudDriveSelected]) {
                NSString *availability = [GLCloudFileWriter isAvailable] ? @"" : @"⚠️ iCloud Drive isn't available on this device right now.\n\n";
                return [NSString stringWithFormat:@"%@This app can save its location data to GeoJSON files in iCloud Drive instead of sending it to a server. The files appear in the Overland folder in iCloud Drive, in the Files app and on your other devices.\n\nTo use iCloud Drive: %@", availability, [GLCloudFileWriter setupInstructions]];
            }
            return @"This app can send its location data to a server of your choosing. For details on the format of the data it sends, visit overland.p3k.app.";
        case EndpointSectionURL:
            if (self.urlIsInvalid) {
                return @"⚠️ Enter a URL that starts with https:// or http://, or leave it empty.";
            }
            return @"The app sends its data to this URL.";
        case EndpointSectionAccessToken:
            return @"Recommended. It is sent to the endpoint in the Authorization HTTP header.";
        case EndpointSectionCustomHeaders:
            return @"Other HTTP headers to send with each request.";
        case EndpointSectionFiles:
            return (self.fileModeControl.selectedSegmentIndex == 1)
                ? @"Only points recorded during trips are saved, in one file per trip in the Trips folder, named by when the trip started."
                : @"Points are saved in one file per day, by the UTC date, such as 2026/10/2026-10-19.geojson.";
        case EndpointSectionDeviceId:
            return [self iCloudDriveSelected]
                ? @"Optional. Identifies this device. It is included in the properties of each point."
                : @"Optional. Identifies this device. It is included in the payload of each record.";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    switch ([self sectionAtIndex:indexPath.section]) {
        case EndpointSectionDestination:
            [self addControl:self.destinationControl toCell:cell];
            break;
        case EndpointSectionURL:
            [self addControl:self.apiEndpointField toCell:cell];
            break;
        case EndpointSectionAccessToken:
            [self addControl:self.accessTokenField toCell:cell];
            break;
        case EndpointSectionCustomHeaders: {
            UIListContentConfiguration *content = [UIListContentConfiguration valueCellConfiguration];
            content.text = @"Custom Headers";
            NSUInteger count = self.pendingCustomHeaders.count;
            content.secondaryText = count > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)count] : @"None";
            cell.contentConfiguration = content;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            break;
        }
        case EndpointSectionFiles:
            [self addControl:self.fileModeControl toCell:cell];
            break;
        case EndpointSectionDeviceId:
            [self addControl:self.deviceIdField toCell:cell];
            break;
    }
    return cell;
}

// Fills the cell with a text field, or with a segmented control and some space around it
- (void)addControl:(UIView *)control toCell:(UITableViewCell *)cell {
    BOOL isField = [control isKindOfClass:[UITextField class]];
    CGFloat inset = isField ? 0 : 8;
    control.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:control];
    UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [control.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [control.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [control.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:inset],
        [control.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-inset],
        [control.heightAnchor constraintGreaterThanOrEqualToConstant:(isField ? 44 : 32)],
    ]];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self sectionAtIndex:indexPath.section] == EndpointSectionCustomHeaders) {
        [self showCustomHeaders];
    }
}

@end
