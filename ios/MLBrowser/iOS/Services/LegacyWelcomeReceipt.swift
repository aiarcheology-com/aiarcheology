import Foundation
import Security

/// Read only the onboarding bit from the pre-1.0.9 record. Missing or unreadable
/// data leaves Welcome due. No legacy record can restrict access to the browser.
struct LegacyWelcomeReceipt: Decodable {
	let day0Shown: Bool

	static func wasShown(in data: Data?) -> Bool {
		guard let data else { return false }
		return (try? JSONDecoder().decode(Self.self, from: data))?.day0Shown == true
	}

	static func keychainData() -> Data? {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: "com.aiarcheology.ios.freeAccess",
			kSecAttrAccount as String: "anchor",
			kSecReturnData as String: true,
			kSecMatchLimit as String: kSecMatchLimitOne
		]
		var item: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
		return item as? Data
	}
}
