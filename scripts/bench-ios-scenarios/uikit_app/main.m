// Native UIKit counterpart for scripts/bench-ios-scenarios.sh.
// Matches scripts/bench-ios-scenarios/bloodkit_app/src/app.blood 1-to-1 in
// content (10,000 items), controls, chrome, and search filtering.
#import <UIKit/UIKit.h>

@interface BenchItem : NSObject
@property (nonatomic, copy) NSString *itemId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *titleLower;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *valueText;
@property (nonatomic, copy) NSString *location;
@property (nonatomic, copy) NSString *schedule;
@property (nonatomic, copy) NSString *notes;
@property (nonatomic, assign) BOOL favorite;
@property (nonatomic, assign) float sunlight;
@property (nonatomic, assign) NSUInteger wateredCount;
@end

@implementation BenchItem
@end

// --- Detail Page (matches BloodKit pushed_page form) ---

@interface BenchDetailViewController : UITableViewController
@property (nonatomic, strong) BenchItem *item;
@end

@implementation BenchDetailViewController

- (instancetype)initWithItem:(BenchItem *)item {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _item = item;
        self.title = item.title;
        self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    }
    return self;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    return section == 0 ? @"Details" : @"Notes";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    return section == 0 ? 5 : 2;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (indexPath.section == 0) {
        if (indexPath.row < 3) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            if (indexPath.row == 0) { cell.textLabel.text = @"Name"; cell.detailTextLabel.text = self.item.title; }
            else if (indexPath.row == 1) { cell.textLabel.text = @"Location"; cell.detailTextLabel.text = self.item.location; }
            else { cell.textLabel.text = @"Schedule"; cell.detailTextLabel.text = self.item.schedule; }
            return cell;
        } else if (indexPath.row == 3) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"Favorite";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = self.item.favorite;
            [sw addTarget:self action:@selector(favChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
            return cell;
        } else {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"Sunlight";
            UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 160, 32)];
            sl.minimumValue = 0.0f;
            sl.maximumValue = 1.0f;
            sl.value = self.item.sunlight;
            [sl addTarget:self action:@selector(sunChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sl;
            return cell;
        }
    } else {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.textColor = UIColor.secondaryLabelColor;
            cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            cell.textLabel.text = self.item.notes;
            return cell;
        } else {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.text = @"Mark Watered";
            cell.textLabel.textColor = self.view.tintColor;
            return cell;
        }
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1 && indexPath.row == 1) {
        self.item.wateredCount += 1;
    }
}

- (void)favChanged:(UISwitch *)sw { self.item.favorite = sw.on; }
- (void)sunChanged:(UISlider *)sl { self.item.sunlight = sl.value; }

@end

// --- New Item Sheet (matches BloodKit sheet form) ---

@interface BenchSheetViewController : UITableViewController
@property (nonatomic, copy) NSString *draftTitle;
@property (nonatomic, copy) NSString *draftSubtitle;
@property (nonatomic, assign) BOOL draftFavorite;
@property (nonatomic, assign) double draftInterval;
@property (nonatomic, assign) float draftPriority;
@property (nonatomic, strong) UIBarButtonItem *saveItem;
@end

@implementation BenchSheetViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = @"New Item";
        _draftTitle = @"";
        _draftSubtitle = @"";
        _draftFavorite = NO;
        _draftInterval = 7.0;
        _draftPriority = 0.5f;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    __weak typeof(self) weakSelf = self;
    UIAction *cancelAct = [UIAction actionWithTitle:@"Close"
                                              image:[UIImage systemImageNamed:@"xmark"]
                                         identifier:nil
                                            handler:^(__kindof UIAction *a) {
        (void)a;
        [weakSelf dismissViewControllerAnimated:YES completion:nil];
    }];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithPrimaryAction:cancelAct];

    UIAction *saveAct = [UIAction actionWithTitle:@"Save"
                                            image:[UIImage systemImageNamed:@"checkmark"]
                                       identifier:nil
                                          handler:^(__kindof UIAction *a) {
        (void)a;
        [weakSelf dismissViewControllerAnimated:YES completion:nil];
    }];
    self.saveItem = [[UIBarButtonItem alloc] initWithPrimaryAction:saveAct];
    self.saveItem.enabled = NO;
    self.navigationItem.rightBarButtonItem = self.saveItem;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { (void)tableView; return 1; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section { (void)tableView; (void)section; return @"Item"; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { (void)tableView; (void)section; return 5; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.row == 0 || indexPath.row == 1) {
        cell.textLabel.text = indexPath.row == 0 ? @"Title" : @"Subtitle";
        UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 200, 32)];
        tf.placeholder = indexPath.row == 0 ? @"Plant name" : @"Care notes";
        tf.textAlignment = NSTextAlignmentRight;
        tf.tag = indexPath.row;
        [tf addTarget:self action:@selector(textChanged:) forControlEvents:UIControlEventEditingChanged];
        cell.accessoryView = tf;
    } else if (indexPath.row == 2) {
        cell.textLabel.text = @"Favorite";
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = self.draftFavorite;
        cell.accessoryView = sw;
    } else if (indexPath.row == 3) {
        cell.textLabel.text = @"Interval (days)";
        UIStepper *st = [[UIStepper alloc] init];
        st.minimumValue = 1.0;
        st.maximumValue = 30.0;
        st.stepValue = 1.0;
        st.value = self.draftInterval;
        cell.accessoryView = st;
    } else {
        cell.textLabel.text = @"Priority";
        UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 160, 32)];
        sl.minimumValue = 0.0f;
        sl.maximumValue = 1.0f;
        sl.value = self.draftPriority;
        cell.accessoryView = sl;
    }
    return cell;
}

- (void)textChanged:(UITextField *)tf {
    if (tf.tag == 0) {
        self.draftTitle = tf.text ?: @"";
        self.saveItem.enabled = self.draftTitle.length > 0;
    } else {
        self.draftSubtitle = tf.text ?: @"";
    }
}

@end

// --- Main List (10,000 items, insetGrouped, UISearchController, large title) ---

@interface BenchListViewController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) NSMutableArray<BenchItem *> *items;
@property (nonatomic, assign) int32_t *filtered;
@property (nonatomic, assign) NSInteger filteredCount;
@property (nonatomic, assign) BOOL hasQuery;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong) UIImage *rowIcon;
@end

@implementation BenchListViewController

static NSString *speciesName(NSUInteger idx) {
    static NSString *const names[10] = {
        @"Monstera Deliciosa", @"Philodendron Birkin", @"Calathea Orbifolia",
        @"Fiddle Leaf Fig", @"Boston Fern", @"Snake Plant",
        @"String of Pearls", @"Rubber Tree", @"Peace Lily", @"Alocasia Polly"
    };
    return names[idx % 10];
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = @"Items";
        _items = [NSMutableArray arrayWithCapacity:10000];
        _filtered = (int32_t *)malloc(sizeof(int32_t) * 10000);
        _filteredCount = 0;
        _hasQuery = NO;
        for (NSUInteger i = 0; i < 10000; i++) {
            NSUInteger n = i + 1;
            NSUInteger bed = (i % 50) + 1;
            NSUInteger days = (i % 14) + 1;
            BenchItem *it = [BenchItem new];
            it.itemId = [NSString stringWithFormat:@"item_%lu", (unsigned long)i];
            it.title = [NSString stringWithFormat:@"%@ - Bed %lu #%lu", speciesName(i), (unsigned long)bed, (unsigned long)n];
            it.titleLower = it.title.lowercaseString;
            it.subtitle = [NSString stringWithFormat:@"Water every %lu days • Indoor", (unsigned long)days];
            it.valueText = [NSString stringWithFormat:@"#%lu", (unsigned long)n];
            it.location = [NSString stringWithFormat:@"Bed %lu • Indoor", (unsigned long)bed];
            it.schedule = [NSString stringWithFormat:@"Every %lu days", (unsigned long)days];
            it.notes = @"Keep soil lightly moist and place in bright indirect sunlight. Rotate pot every two weeks for even growth.";
            it.favorite = (i % 5) == 0;
            it.sunlight = (float)((i % 10) + 1) / 10.0f;
            [_items addObject:it];
        }
    }
    return self;
}

- (void)dealloc {
    free(_filtered);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.rowIcon = [UIImage systemImageNamed:@"leaf.fill"];

    __weak typeof(self) weakSelf = self;
    UIAction *newAct = [UIAction actionWithTitle:@"New"
                                           image:[UIImage systemImageNamed:@"plus"]
                                      identifier:nil
                                         handler:^(__kindof UIAction *a) {
        (void)a;
        [weakSelf openSheet];
    }];
    UIBarButtonItem *newBtn = [[UIBarButtonItem alloc] initWithPrimaryAction:newAct];
    newBtn.accessibilityLabel = @"New";
    self.navigationItem.rightBarButtonItem = newBtn;

    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.obscuresBackgroundDuringPresentation = NO;
    sc.automaticallyShowsCancelButton = YES;
    sc.searchResultsUpdater = self;
    sc.searchBar.placeholder = @"Search 10,000 items";
    self.searchController = sc;
    self.navigationItem.searchController = sc;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
}

- (void)openSheet {
    BenchSheetViewController *sheet = [[BenchSheetViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:sheet];
    UISheetPresentationController *sp = nav.sheetPresentationController;
    if (sp) {
        sp.detents = @[
            [UISheetPresentationControllerDetent mediumDetent],
            [UISheetPresentationControllerDetent largeDetent],
        ];
        sp.prefersGrabberVisible = YES;
    }
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *raw = searchController.searchBar.text ?: @"";
    if (raw.length == 0) {
        self.hasQuery = NO;
        self.filteredCount = 0;
    } else {
        NSString *q = raw.lowercaseString;
        NSInteger count = 0;
        NSArray<BenchItem *> *items = self.items;
        NSUInteger total = items.count;
        for (NSUInteger i = 0; i < total; i++) {
            if ([items[i].titleLower rangeOfString:q options:NSLiteralSearch].location != NSNotFound) {
                self.filtered[count++] = (int32_t)i;
            }
        }
        self.hasQuery = YES;
        self.filteredCount = count;
    }
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { (void)tableView; return 1; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return self.hasQuery ? self.filteredCount : (NSInteger)self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const reuseId = @"BenchRow";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuseId];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    NSInteger idx = self.hasQuery ? self.filtered[indexPath.row] : indexPath.row;
    BenchItem *it = self.items[(NSUInteger)idx];
    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    cfg.text = it.title;
    cfg.secondaryText = it.subtitle;
    cfg.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    cfg.image = self.rowIcon;
    cfg.imageProperties.tintColor = UIColor.systemGreenColor;
    cell.contentConfiguration = cfg;
    cell.accessibilityLabel = it.title;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger idx = self.hasQuery ? self.filtered[indexPath.row] : indexPath.row;
    BenchDetailViewController *det = [[BenchDetailViewController alloc] initWithItem:self.items[(NSUInteger)idx]];
    [self.navigationController pushViewController:det animated:YES];
}

@end

// --- Scene & App Delegate ---

@interface BenchSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation BenchSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    (void)session; (void)opts;
    UIWindowScene *ws = (UIWindowScene *)scene;
    UIWindow *w = [[UIWindow alloc] initWithWindowScene:ws];
    BenchListViewController *root = [[BenchListViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:root];
    nav.navigationBar.prefersLargeTitles = YES;
    w.rootViewController = nav;
    self.window = w;
    [w makeKeyAndVisible];
}
@end

@interface BenchAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation BenchAppDelegate
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    (void)app; (void)opts;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:session.role];
    cfg.delegateClass = BenchSceneDelegate.class;
    return cfg;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(BenchAppDelegate.class));
    }
}
