//
//  CategoryCatalog.swift
//  PocketTrack
//
//  Curated SF Symbols, brand/semantic color swatches, and safe symbol/hex resolvers
//  for Custom Category Management.
//

import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Curated SF Symbol entry with searchable keywords and VoiceOver-friendly label.
struct CategoryIconOption: Identifiable, Hashable, Sendable {
    let symbolName: String
    let label: String
    let keywords: [String]

    var id: String { symbolName }

    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if label.localizedCaseInsensitiveContains(trimmed) || symbolName.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        return keywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}

/// Curated accessible color swatch stored as a 6-digit uppercase `#RRGGBB` hex string.
struct CategoryColorOption: Identifiable, Hashable, Sendable {
    let name: String
    let hex: String

    var id: String { hex }
}

/// Centralized catalog of curated category icons, colors, and safe runtime fallbacks.
nonisolated enum CategoryCatalog {
    static let fallbackSymbolName = "square.grid.2x2.fill"
    static let defaultColorHex = "#0C8655"

    /// 16 curated colors matching PocketTrack's Navy & Emerald design language plus full semantic spectrum.
    static let curatedColors: [CategoryColorOption] = [
        CategoryColorOption(name: "Emerald", hex: "#0C8655"),
        CategoryColorOption(name: "Green", hex: "#16A34A"),
        CategoryColorOption(name: "Teal", hex: "#0D9488"),
        CategoryColorOption(name: "Cyan", hex: "#0891B2"),
        CategoryColorOption(name: "Blue", hex: "#2563EB"),
        CategoryColorOption(name: "Indigo", hex: "#4F46E5"),
        CategoryColorOption(name: "Purple", hex: "#9333EA"),
        CategoryColorOption(name: "Pink", hex: "#DB2777"),
        CategoryColorOption(name: "Red", hex: "#DC2626"),
        CategoryColorOption(name: "Orange", hex: "#EA580C"),
        CategoryColorOption(name: "Amber", hex: "#D97706"),
        CategoryColorOption(name: "Yellow", hex: "#CA8A04"),
        CategoryColorOption(name: "Brown", hex: "#92400E"),
        CategoryColorOption(name: "Gray", hex: "#64748B"),
        CategoryColorOption(name: "Navy", hex: "#0B172C"),
        CategoryColorOption(name: "Mint", hex: "#14B8A6")
    ]

    /// 75 curated SF Symbols spanning personal expenses, income, lifestyle, and miscellaneous spending.
    static let curatedIcons: [CategoryIconOption] = [
        // Food & Restaurants
        CategoryIconOption(symbolName: "fork.knife", label: "Dining & Restaurants", keywords: ["food", "restaurant", "dinner", "lunch", "eat", "meal"]),
        CategoryIconOption(symbolName: "cup.and.saucer.fill", label: "Coffee & Cafe", keywords: ["coffee", "tea", "chai", "cafe", "food", "snack"]),
        CategoryIconOption(symbolName: "takeoutbag.and.cup.and.straw.fill", label: "Takeout & Delivery", keywords: ["food", "delivery", "swiggy", "zomato", "takeout", "fast food"]),
        CategoryIconOption(symbolName: "birthday.cake.fill", label: "Bakery & Treats", keywords: ["cake", "dessert", "sweet", "party", "food"]),
        CategoryIconOption(symbolName: "mug.fill", label: "Drinks & Beverages", keywords: ["drink", "tea", "coffee", "beverage", "food"]),

        // Shopping
        CategoryIconOption(symbolName: "bag.fill", label: "Shopping Bag", keywords: ["shopping", "retail", "mall", "store", "buy"]),
        CategoryIconOption(symbolName: "cart.fill", label: "Shopping Cart", keywords: ["shopping", "online", "cart", "ecommerce", "amazon", "flipkart"]),
        CategoryIconOption(symbolName: "tag.fill", label: "Deals & Purchases", keywords: ["shopping", "tag", "discount", "price"]),
        CategoryIconOption(symbolName: "storefront.fill", label: "Local Store", keywords: ["shop", "store", "market", "shopping"]),
        CategoryIconOption(symbolName: "tshirt.fill", label: "Clothing & Apparel", keywords: ["clothes", "fashion", "apparel", "shopping", "shirt"]),

        // Groceries
        CategoryIconOption(symbolName: "basket.fill", label: "Groceries", keywords: ["groceries", "supermarket", "kirana", "vegetables", "food"]),
        CategoryIconOption(symbolName: "carrot.fill", label: "Fresh Produce", keywords: ["groceries", "vegetables", "fruit", "market"]),
        CategoryIconOption(symbolName: "leaf.fill", label: "Organic & Produce", keywords: ["groceries", "organic", "vegan", "produce"]),

        // Transport & Fuel
        CategoryIconOption(symbolName: "tram.fill", label: "Metro & Transit", keywords: ["transport", "metro", "train", "commute", "rail"]),
        CategoryIconOption(symbolName: "car.fill", label: "Car & Cab", keywords: ["transport", "car", "cab", "uber", "ola", "auto", "taxi"]),
        CategoryIconOption(symbolName: "bus.fill", label: "Bus", keywords: ["transport", "bus", "commute", "travel"]),
        CategoryIconOption(symbolName: "bicycle", label: "Bike & Cycle", keywords: ["transport", "bike", "cycle", "scooter"]),
        CategoryIconOption(symbolName: "ferry.fill", label: "Ferry & Boat", keywords: ["transport", "ferry", "boat", "travel"]),
        CategoryIconOption(symbolName: "fuelpump.fill", label: "Fuel & Petrol", keywords: ["fuel", "petrol", "diesel", "gas", "pump", "transport"]),
        CategoryIconOption(symbolName: "ev.charger.fill", label: "EV Charging", keywords: ["fuel", "ev", "electric", "charging", "car"]),

        // Education & College
        CategoryIconOption(symbolName: "book.fill", label: "Books & Study", keywords: ["education", "books", "reading", "study", "school"]),
        CategoryIconOption(symbolName: "books.vertical.fill", label: "Library & Courses", keywords: ["education", "courses", "library", "study", "college"]),
        CategoryIconOption(symbolName: "pencil.and.ruler.fill", label: "Stationery & Supplies", keywords: ["education", "stationery", "school", "supplies"]),
        CategoryIconOption(symbolName: "graduationcap.fill", label: "College & Tuition", keywords: ["college", "tuition", "university", "fees", "education", "degree"]),
        CategoryIconOption(symbolName: "backpack.fill", label: "Campus & School", keywords: ["college", "school", "campus", "bag", "education"]),
        CategoryIconOption(symbolName: "building.columns.fill", label: "University & Banking", keywords: ["college", "university", "bank", "institution", "fees"]),

        // Healthcare
        CategoryIconOption(symbolName: "heart.fill", label: "Health & Wellness", keywords: ["health", "healthcare", "medical", "wellness"]),
        CategoryIconOption(symbolName: "cross.case.fill", label: "Medical & Clinic", keywords: ["healthcare", "doctor", "hospital", "clinic", "medical"]),
        CategoryIconOption(symbolName: "pills.fill", label: "Pharmacy & Medicine", keywords: ["healthcare", "medicine", "pharmacy", "pills"]),
        CategoryIconOption(symbolName: "stethoscope", label: "Doctor Visit", keywords: ["healthcare", "doctor", "checkup", "medical"]),

        // Entertainment & Subscriptions
        CategoryIconOption(symbolName: "film.fill", label: "Movies & Cinema", keywords: ["entertainment", "movie", "cinema", "film"]),
        CategoryIconOption(symbolName: "gamecontroller.fill", label: "Gaming", keywords: ["entertainment", "games", "gaming", "console"]),
        CategoryIconOption(symbolName: "music.note", label: "Music & Concerts", keywords: ["entertainment", "music", "spotify", "concert", "audio"]),
        CategoryIconOption(symbolName: "ticket.fill", label: "Events & Tickets", keywords: ["entertainment", "tickets", "events", "show"]),
        CategoryIconOption(symbolName: "theatermasks.fill", label: "Shows & Arts", keywords: ["entertainment", "theater", "comedy", "arts"]),
        CategoryIconOption(symbolName: "repeat.circle.fill", label: "Subscriptions", keywords: ["subscriptions", "recurring", "membership", "plan"]),
        CategoryIconOption(symbolName: "play.tv.fill", label: "Streaming TV", keywords: ["subscriptions", "streaming", "netflix", "ott", "tv", "entertainment"]),
        CategoryIconOption(symbolName: "icloud.fill", label: "Cloud & Apps", keywords: ["subscriptions", "icloud", "software", "saas", "app"]),
        CategoryIconOption(symbolName: "newspaper.fill", label: "News & Magazines", keywords: ["subscriptions", "news", "magazine", "reading"]),

        // Travel
        CategoryIconOption(symbolName: "airplane", label: "Flights & Travel", keywords: ["travel", "flight", "airplane", "trip", "vacation"]),
        CategoryIconOption(symbolName: "suitcase.fill", label: "Trips & Luggage", keywords: ["travel", "luggage", "holiday", "vacation", "trip"]),
        CategoryIconOption(symbolName: "map.fill", label: "Navigation & Tours", keywords: ["travel", "tour", "trip", "map"]),
        CategoryIconOption(symbolName: "bed.double.fill", label: "Hotels & Stays", keywords: ["travel", "hotel", "stay", "accommodation", "lodge"]),

        // Rent, Electricity, Internet & Mobile
        CategoryIconOption(symbolName: "house.fill", label: "Rent & Housing", keywords: ["rent", "home", "house", "apartment", "housing", "maintenance"]),
        CategoryIconOption(symbolName: "building.2.fill", label: "Apartment & Society", keywords: ["rent", "apartment", "society", "maintenance", "building"]),
        CategoryIconOption(symbolName: "key.fill", label: "Lease & Deposit", keywords: ["rent", "key", "lease", "deposit", "housing"]),
        CategoryIconOption(symbolName: "bolt.fill", label: "Electricity & Power", keywords: ["electricity", "power", "bill", "utilities", "energy"]),
        CategoryIconOption(symbolName: "lightbulb.fill", label: "Utilities & Lighting", keywords: ["electricity", "utilities", "light", "bill"]),
        CategoryIconOption(symbolName: "powerplug.fill", label: "Appliances & Power", keywords: ["electricity", "plug", "power", "utilities"]),
        CategoryIconOption(symbolName: "wifi", label: "Internet & Broadband", keywords: ["internet", "wifi", "broadband", "fiber", "bill"]),
        CategoryIconOption(symbolName: "globe", label: "Online & Web", keywords: ["internet", "web", "domain", "online"]),
        CategoryIconOption(symbolName: "iphone", label: "Mobile Recharge", keywords: ["mobile", "recharge", "phone", "sim", "prepaid", "postpaid"]),
        CategoryIconOption(symbolName: "phone.fill", label: "Phone & Calls", keywords: ["mobile", "recharge", "phone", "telecom"]),
        CategoryIconOption(symbolName: "antenna.radiowaves.left.and.right", label: "Telecom & Data", keywords: ["mobile", "recharge", "network", "data", "internet"]),

        // Salary, Freelance, Business, Investments & Savings
        CategoryIconOption(symbolName: "banknote.fill", label: "Salary & Paycheck", keywords: ["salary", "income", "paycheck", "cash", "wage"]),
        CategoryIconOption(symbolName: "indianrupeesign.circle.fill", label: "Rupee Income", keywords: ["salary", "inr", "rupee", "money", "income", "savings"]),
        CategoryIconOption(symbolName: "wallet.bifold.fill", label: "Wallet & Allowance", keywords: ["wallet", "pocket", "savings", "budget", "cash"]),
        CategoryIconOption(symbolName: "laptopcomputer", label: "Freelancing", keywords: ["freelance", "freelancing", "remote", "consulting", "tech", "income"]),
        CategoryIconOption(symbolName: "desktopcomputer", label: "Tech & Workstation", keywords: ["freelancing", "computer", "work", "office"]),
        CategoryIconOption(symbolName: "paintbrush.fill", label: "Design & Creative", keywords: ["freelancing", "design", "art", "creative"]),
        CategoryIconOption(symbolName: "briefcase.fill", label: "Business & Work", keywords: ["business", "office", "client", "work", "income"]),
        CategoryIconOption(symbolName: "building.fill", label: "Company & Enterprise", keywords: ["business", "office", "company", "corporate"]),
        CategoryIconOption(symbolName: "chart.bar.fill", label: "Revenue & Analytics", keywords: ["business", "revenue", "sales", "analytics"]),
        CategoryIconOption(symbolName: "chart.line.uptrend.xyaxis", label: "Investments & Stocks", keywords: ["investments", "stocks", "mutual funds", "sip", "equity", "returns"]),
        CategoryIconOption(symbolName: "chart.pie.fill", label: "Portfolio & Funds", keywords: ["investments", "portfolio", "mutual funds", "allocation"]),
        CategoryIconOption(symbolName: "percent", label: "Interest & Dividends", keywords: ["investments", "interest", "dividend", "tax", "savings"]),
        CategoryIconOption(symbolName: "shield.fill", label: "Savings & Emergency", keywords: ["savings", "emergency", "insurance", "reserve", "security"]),
        CategoryIconOption(symbolName: "lock.fill", label: "Fixed Deposit & Vault", keywords: ["savings", "fd", "locker", "vault", "deposit"]),

        // Gifts, Family, Pets, Fitness & Miscellaneous
        CategoryIconOption(symbolName: "gift.fill", label: "Gifts & Celebrations", keywords: ["gifts", "gift", "present", "birthday", "festival"]),
        CategoryIconOption(symbolName: "party.popper.fill", label: "Festivals & Events", keywords: ["gifts", "party", "festival", "celebration"]),
        CategoryIconOption(symbolName: "figure.2.and.child.holdinghands", label: "Family & Kids", keywords: ["family", "kids", "parents", "children", "home"]),
        CategoryIconOption(symbolName: "person.2.fill", label: "Household & Partner", keywords: ["family", "partner", "shared", "people"]),
        CategoryIconOption(symbolName: "pawprint.fill", label: "Pets & Vet", keywords: ["pets", "dog", "cat", "vet", "animal"]),
        CategoryIconOption(symbolName: "figure.run", label: "Fitness & Running", keywords: ["fitness", "gym", "running", "health", "workout"]),
        CategoryIconOption(symbolName: "dumbbell.fill", label: "Gym & Weights", keywords: ["fitness", "gym", "workout", "exercise"]),
        CategoryIconOption(symbolName: "wrench.and.screwdriver.fill", label: "Repairs & Maintenance", keywords: ["misc", "miscellaneous", "repair", "tools", "service"]),
        CategoryIconOption(symbolName: "shippingbox.fill", label: "Courier & Parcels", keywords: ["misc", "miscellaneous", "shipping", "parcel", "delivery"]),
        CategoryIconOption(symbolName: "doc.text.fill", label: "Taxes & Paperwork", keywords: ["misc", "miscellaneous", "tax", "fee", "document"]),
        CategoryIconOption(symbolName: "square.grid.2x2.fill", label: "Miscellaneous", keywords: ["misc", "miscellaneous", "other", "general"])
    ]

    /// Validates whether a symbol exists on the active OS runtime, falling back cleanly if unavailable.
    static func safeSymbolName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isValidSymbol(trimmed) else {
            return fallbackSymbolName
        }
        return trimmed
    }

    static func isValidSymbol(_ symbolName: String) -> Bool {
        let trimmed = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        #if canImport(UIKit)
        return UIImage(systemName: trimmed) != nil
        #else
        return true
        #endif
    }

    /// Normalizes a 6-digit hex string to `#RRGGBB` uppercase or returns `nil` if invalid.
    static func normalizedHex(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            trimmed.removeFirst()
        }
        guard trimmed.count == 6,
              trimmed.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return "#" + trimmed.uppercased()
    }
}
