import XCTest
@testable import AQTV

@MainActor
final class SubscriptionModelTests: XCTestCase {
    func testDecodeRealShareUpdateListPayload() throws {
        let json = """
        {
          "status": 0,
          "errno": 0,
          "req_id": "84e7e9a6f84723b041adefcd85a5c30d",
          "data": {
            "total": 2,
            "share_list": [
              {
                "title": "一丨崭苍宆",
                "url_type": 1,
                "share_url": "https://pan.quark.cn/s/6ca435433ef5",
                "size": 13988078119,
                "audit_status": 1,
                "status": 1,
                "stoken": "yG+Kt54kMujKgu/xRY3MDtboS3t4ywOHvu1uneh0FVU=",
                "pwd_id": "6ca435433ef5",
                "updated_at": "2026-12-01T17:08:09.162+0800",
                "last_file_update_at": 1796019135723,
                "file_update_cnt": 1,
                "save_as_status": 0
              },
              {
                "title": "已同步剧集",
                "size": 46744183063,
                "audit_status": 1,
                "status": 1,
                "stoken": "abc",
                "pwd_id": "b6168dd256aa",
                "last_file_update_at": 1796004159092,
                "file_update_cnt": 0,
                "save_as_status": 1
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let resp = try JSONDecoder().decode(QuarkShareUpdateListResponse.self, from: json)
        XCTAssertEqual(resp.data?.total, 2)
        let list = resp.data?.shareList ?? []
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].pwdID, "6ca435433ef5")
        XCTAssertTrue(list[0].hasPendingUpdates)
        XCTAssertTrue(list[0].isAvailable)
        XCTAssertFalse(list[1].hasPendingUpdates)
    }

    func testDecodeRealIncUpdateListPayload() throws {
        let json = """
        {
          "status": 0,
          "errno": 0,
          "data": {
            "share_inc_update": {
              "total": 1,
              "list": [
                {
                  "fid": "db8fa867d4474caab7c817d33ef40963",
                  "thumbnail": "https://thumb-c-zb.drive.quark.cn/demo/thumb",
                  "size": 650476756,
                  "file_name": "20.mkv",
                  "updated_at": 1796019135723,
                  "file_type": 1,
                  "order_id": 1,
                  "pdir_fid": "6e66d97ad12c407185d0efc12b5d1f05"
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let resp = try JSONDecoder().decode(QuarkShareIncUpdateResponse.self, from: json)
        let items = resp.data?.shareIncUpdate?.list ?? []
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].fileName, "20.mkv")
        XCTAssertTrue(items[0].isVideo)
        XCTAssertEqual(items[0].thumbnailURL, "https://thumb-c-zb.drive.quark.cn/demo/thumb")
    }

    func testSafeFolderNameAndBindingPersistence() {
        let sub = QuarkShareSubscription(title: "  星际/漫游:4K*  ", pwdID: "pwd123", stoken: "tok")
        XCTAssertEqual(sub.safeFolderName, "星际 漫游 4K")

        let suiteName = "AQTVTests.SubBindings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let key = "test_bindings"
        let binding = SubscriptionStore.FolderBinding(fid: "dir_999", displayPath: "/追剧/星际漫游")
        SubscriptionStore.saveBindings(["pwd123": binding], key: key, defaults: defaults)

        let loaded = SubscriptionStore.loadBindings(key: key, defaults: defaults)
        XCTAssertEqual(loaded["pwd123"], binding)
    }

    func testRecentUpdateDetectionHandlesSaveAsStatusAndTimestampFormats() {
        let now = Date(timeIntervalSince1970: 1_796_200_000)

        // 1. 尚未转存 (save_as_status = 0) 且有新更新 (file_update_cnt = 2) 且为 10 位秒级时间戳
        let subSeconds = QuarkShareSubscription(
            title: "秒级时间戳新更新",
            pwdID: "p1",
            stoken: "s1",
            status: 1,
            auditStatus: 1,
            lastFileUpdateAt: Int64(now.timeIntervalSince1970) - 3600,
            fileUpdateCount: 2,
            saveAsStatus: 0
        )
        XCTAssertTrue(subSeconds.hasPendingUpdates)
        XCTAssertTrue(subSeconds.isUpdatedWithinDays(7, now: now))

        // 1b. 手机端已转存过 (save_as_status = 1) 不应重复计入待更新
        let subAlreadySaved = QuarkShareSubscription(
            title: "手机端已转存",
            pwdID: "p1b",
            stoken: "s1b",
            status: 1,
            auditStatus: 1,
            lastFileUpdateAt: Int64(now.timeIntervalSince1970) - 1800,
            fileUpdateCount: 2,
            saveAsStatus: 1
        )
        XCTAssertFalse(subAlreadySaved.hasPendingUpdates)

        // 2. 夸克服务端未下发 file_update_cnt（为 0）且 audit_status == 4，但 save_as_status == 0 且在 7 天内更新，仍应识别为待更新
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        let recentText = df.string(from: now.addingTimeInterval(-2 * 86_400))
        let subNoCount = QuarkShareSubscription(
            title: "沧丨沅图第三季",
            pwdID: "p2",
            stoken: "s2",
            status: 1,
            auditStatus: 4,
            updatedAtText: recentText,
            lastFileUpdateAt: 0,
            fileUpdateCount: 0,
            saveAsStatus: 0
        )
        XCTAssertTrue(subNoCount.hasPendingUpdates)
        XCTAssertTrue(subNoCount.isUpdatedWithinDays(7, now: now))

        // 3. 超过 7 天的旧更新仍被过滤
        let subOld = QuarkShareSubscription(
            title: "10天前旧更新",
            pwdID: "p3",
            stoken: "s3",
            status: 1,
            auditStatus: 1,
            lastFileUpdateAt: Int64((now.timeIntervalSince1970 - 10 * 86_400) * 1000),
            fileUpdateCount: 3,
            saveAsStatus: 0
        )
        XCTAssertFalse(subOld.isUpdatedWithinDays(7, now: now))
    }
}
