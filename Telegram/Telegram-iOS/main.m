#import <UIKit/UIKit.h>

#ifdef SG_FIREBASE
#import <FirebaseCore/FirebaseCore.h>
#import <FirebaseAnalytics/FirebaseAnalytics.h>
#import <FirebaseCrashlytics/FirebaseCrashlytics.h>

static void applyFirebasePreferences(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL analytics = [defaults boolForKey:@"sg.extera.useGoogleAnalytics"];
    BOOL crashes = [defaults boolForKey:@"sg.extera.useGoogleCrashlytics"];
    if (!FIRApp.defaultApp) {
        if (!analytics && !crashes) return;
        [FIRApp configure];
    }
    [FIRAnalytics setAnalyticsCollectionEnabled:analytics];
    if (!analytics) [FIRAnalytics resetAnalyticsData];
    FIRCrashlytics *reporter = FIRCrashlytics.crashlytics;
    [reporter setCrashlyticsCollectionEnabled:crashes];
    if (!crashes) [reporter deleteUnsentReports];
}

static void installFirebasePreferences(void) {
    NSString *path = [NSBundle.mainBundle pathForResource:@"GoogleService-Info" ofType:@"plist"];
    if (!path) return;
    FIROptions *options = [[FIROptions alloc] initWithContentsOfFile:path];
    if (![options.bundleID isEqualToString:NSBundle.mainBundle.bundleIdentifier]) return;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"sg.firebaseAvailable": @YES}];
    [NSNotificationCenter.defaultCenter addObserverForName:@"sg.firebasePreferencesChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        applyFirebasePreferences();
    }];
    applyFirebasePreferences();
}
#endif

int main(int argc, char *argv[]) {
    @autoreleasepool {
#ifdef SG_FIREBASE
        installFirebasePreferences();
#endif
        return UIApplicationMain(argc, argv, @"Application", @"AppDelegate");
    }
}
