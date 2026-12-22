import Foundation

/// Everyday words the main list (built from film and TV subtitles) is missing, mostly about phones,
/// apps and the internet. Without them a slip on one of these words has nothing to be corrected to.
enum ModernWords {
    /// Used about as often as "tonight's plans" words like "garage" or "keyboard".
    private static let common = """
    app apps wifi online website websites email emails emailed emailing text texted texting texts selfie selfies emoji emojis
    google googled googling youtube facebook instagram snapchat tiktok twitter reddit discord spotify netflix amazon iphone
    iphones ipad airpods android laptop laptops charger chargers bluetooth screenshot screenshots password passwords login
    username download downloads downloaded downloading upload uploads uploaded uploading update updates updated updating
    podcast podcasts playlist playlists livestream streaming autocorrect autocorrects autocorrected keyboards typo typos
    lol lmao omg idk tbh btw brb ngl smh fyi asap gonna wanna gotta kinda sorta dunno lemme gimme y'all bestie vibe vibes
    vibing cringe hangout meetup brunch latte smoothie gym workouts crossfit covid vaccine vaccinated zoom facetime uber
    ubers lyft doordash venmo paypal airbnb costco starbucks chipotle tesla crypto bitcoin gpu gpus cpu laggy lagging glitchy
    glitches buggy bugs feature features settings notification notifications widget widgets swipe swiping swiped scrolling
    scrolled unread hashtag influencer influencers follower followers unfollow vlog blog blogs blogging meme memes
    """
    /// Real, but rarer.
    private static let rarer = """
    autocorrection autocorrecting autocomplete autofill typeface screenshotted chatbot chatbots chatgpt openai anthropic claude
    gemini siri alexa github gitlab codebase refactor refactored refactoring frontend backend api apis json html css
    javascript typescript python database databases server servers localhost deploy deployed deploying deployment repo repos
    commit commits committed async config configs debug debugging debugged debugger simulator plugin plugins dropdown
    popup popups sidebar tooltip checkbox homepage landing url urls pdf pdfs usb hdmi ssd nvidia playstation xbox
    nintendo fortnite minecraft roblox iphone's ios macbook macbooks imac macos windows chromebook smartwatch earbuds
    hotspot router routers modem broadband ethernet firewall vpn cybersecurity phishing malware ransomware encryption
    encrypted decrypt authenticator biometric unsubscribe unsubscribed resubscribe paywall freelancer freelancers startup
    startups coworking onboarding offsite deliverable deliverables roadmap stakeholder stakeholders spreadsheet spreadsheets
    powerpoint webinar webinars remotely reschedule rescheduled rescheduling reimbursement workflow workflows linkedin
    tinder hinge bumble pinterest whatsapp telegram wechat etsy ebay shopify walmart kroger ikea sephora lululemon
    kombucha matcha oat avocado quinoa charcuterie airdrop airdropped airtag airtags carplay magsafe touchscreen touchscreens
    trackpad haptic haptics backspace spacebar capslock emoticon copypaste customizable customization customize customized
    toggle toggles toggled reinstall reinstalled uninstall uninstalled rebooted rebooting prepaid contactless rideshare
    carpool staycation glamping sunscreen skincare mindfulness wellness telehealth ozempic pilates peloton fitbit pickleball
    disc playlist's binge binged bingeing spoilers fandom cosplay anime manga kpop ghosted ghosting simp yeet sus bussin rizz
    delulu situationship gaslight gaslighting gaslit unhinged lowkey highkey deets merch promo promos preorder preordered
    refurbished drone drones hoverboard scooters ev evs solar thermostat dashcam livestreamed streamer streamers subreddit
    """

    /// Names of apps, shops and tools, so that typing one isn't taken for a slip.
    private static let names = """
    dropbox figma notion vercel supabase tailwind kubernetes docker webhook webhooks swiftui xcode grafana postgres redis nginx
    airtable samsung lenovo logitech garmin sonos roku hulu peacock crunchyroll patreon substack quora yelp zillow redfin
    robinhood coinbase fidelity chime klarna affirm instacart grubhub postmates wendys arbys popeyes panera chick-fil-a
    anker belkin dyson roomba kindle audible goodreads strava duolingo canva slack trello asana jira zapier mailchimp
    squarespace wix wordpress godaddy namecheap cloudflare heroku netlify firebase mongodb mysql sqlite graphql nodejs
    reactjs nextjs vite pytorch tensorflow ubuntu debian linux chatgpt copilot perplexity midjourney elevenlabs
    aldi walgreens cvs lowes wayfair temu shein zara nordstrom marshalls petco petsmart wingstop chilis applebees
    """

    private static let entries: [(String, Double)] = {
        func list(_ s: String, _ count: Double) -> [(String, Double)] {
            s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map { (String($0), count) }
        }
        return list(common, 6000) + list(rarer, 1200) + list(names, 900)
    }()

    /// The word list with these words in it. One the list already has ("typo", rare in films) counts at least this much.
    static func added(to list: [(String, Double)]) -> [(String, Double)] {
        var extra = Dictionary(entries, uniquingKeysWith: max)
        return list.map { ($0.0, max($0.1, extra.removeValue(forKey: $0.0) ?? 0)) } + extra.map { ($0.key, $0.value) }
    }
}
