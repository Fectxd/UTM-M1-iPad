//
// Copyright © 2020 osy. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

#import "UTMLocationManager.h"
#import "UTMLogging.h"
@import CoreLocation;
@import UIKit;

@interface UTMLocationManager () <CLLocationManagerDelegate>

@property (nonatomic) CLLocationManager *locationManager;
@property (nonatomic) BOOL wanted;
@property (nonatomic) BOOL running;

@end

@implementation UTMLocationManager

+ (instancetype)sharedInstance {
    static id sharedInstance = nil;

    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [[self alloc] init];
        UTMLocationManager *instance = sharedInstance;
        instance.locationManager = [[CLLocationManager alloc] init];
        instance.locationManager.delegate = instance;
        // UTM fork: location is only a background keep-alive, the position is
        // never used. Ask for the coarsest accuracy (cell/Wi-Fi, no GPS) and
        // no movement updates, and only run it while UTM is in the background.
        instance.locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers;
        instance.locationManager.distanceFilter = CLLocationDistanceMax;
        instance.locationManager.pausesLocationUpdatesAutomatically = NO;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:instance selector:@selector(appWillResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
        [center addObserver:instance selector:@selector(appDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    });

    return sharedInstance;
}

- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray *)locations {
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    UTMLog(@"Location manager failed with: %@", error);
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    if (manager.authorizationStatus == kCLAuthorizationStatusDenied) {
        UTMLog(@"Location services are disabled in settings.");
    } else if (self.wanted && UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        [self beginUpdates];
    }
}

- (void)appWillResignActive:(NSNotification *)notification {
    if (self.wanted) {
        [self beginUpdates];
    }
}

- (void)appDidBecomeActive:(NSNotification *)notification {
    [self endUpdates];
}

- (void)beginUpdates {
    if (self.running) {
        return;
    }
    self.locationManager.allowsBackgroundLocationUpdates = YES;
    [self.locationManager startUpdatingLocation];
    self.running = YES;
    UTMLog(@"Background keep-alive: location updates started");
}

- (void)endUpdates {
    if (!self.running) {
        return;
    }
    [self.locationManager stopUpdatingLocation];
    self.running = NO;
    UTMLog(@"Background keep-alive: location updates stopped");
}

/// Called when a VM display appears: location will run only while UTM is in the background.
- (void)startUpdatingLocation {
    [self.locationManager requestAlwaysAuthorization];
    self.wanted = YES;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        [self beginUpdates];
    }
}

/// Called when the VM display goes away: no keep-alive needed any more.
- (void)stopUpdatingLocation {
    self.wanted = NO;
    [self endUpdates];
}

@end
