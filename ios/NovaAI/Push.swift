import UIKit
import UserNotifications
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application:UIApplication,didFinishLaunchingWithOptions launchOptions:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool {UNUserNotificationCenter.current().delegate=self;return true}
    func application(_ application:UIApplication,didRegisterForRemoteNotificationsWithDeviceToken deviceToken:Data) {
        let token=deviceToken.map{String(format:"%02x",$0)}.joined()
        UserDefaults.standard.set(token,forKey:"apnsToken")
        NotificationCenter.default.post(name:Notification.Name("NovaPushToken"),object:nil)
    }
    func application(_ application:UIApplication,didFailToRegisterForRemoteNotificationsWithError error:Error){UserDefaults.standard.set(error.localizedDescription,forKey:"apnsError")}
    func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse,withCompletionHandler completionHandler:@escaping ()->Void){
        if let job=response.notification.request.content.userInfo["job_id"] as? String{UserDefaults.standard.set(job,forKey:"pushJob");NotificationCenter.default.post(name:Notification.Name("NovaPushJob"),object:nil)}
        completionHandler()
    }
}
