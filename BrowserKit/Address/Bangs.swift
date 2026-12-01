import Foundation

/// Bangs: `!w octopus` or `octopus !w` goes straight to that site's search.
/// Browser's own table, matched here; nothing is fetched to resolve one, and a
/// bang works with or without a search engine set. `%s` is where the words
/// go; a bang on its own goes to the site's front page.
public enum Bangs {
    nonisolated public struct Bang: Sendable {
        /// The site's search, with `%s` where the words go.
        public let search: String
        /// Where the bang goes on its own.
        public let home: String

        /// `home`, unless given, is the search address's front page.
        init(_ search: String, home: String? = nil) {
            self.search = search
            self.home = home ?? URL(string: search.replacingOccurrences(of: "%s", with: "")).flatMap { url in
                url.scheme.flatMap { scheme in url.host.map { "\(scheme)://\($0)/" } }
            } ?? search
        }
    }

    /// The bang at either end of what was typed, turned into where it goes.
    public static func resolve(_ typed: String) -> URL? {
        var words = typed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let leading = words.firstIndex { $0.count > 1 && $0.hasPrefix("!") }
        let trailing = words.firstIndex { $0.count > 1 && $0.hasSuffix("!") && $0.first != "!" }
        guard let index = leading ?? trailing, index == 0 || index == words.count - 1 else { return nil }
        let token = words.remove(at: index)
        let key = (token.hasPrefix("!") ? String(token.dropFirst()) : String(token.dropLast())).lowercased()
        guard let bang = table[key] else { return nil }
        let query = words.joined(separator: " ")
        return query.isEmpty ? URL(string: bang.home) : Address.search(query, template: bang.search)
    }

    public static let table: [String: Bang] = {
        var table: [String: Bang] = [:]
        func add(_ keys: [String], _ bang: Bang) { for key in keys { table[key] = bang } }
        func b(_ search: String, _ home: String? = nil) -> Bang { Bang(search, home: home) }

        // Search engines
        add(["g", "google"], b("https://www.google.com/search?q=%s"))
        add(["ddg", "d", "duckduckgo"], b("https://duckduckgo.com/?q=%s"))
        add(["ddgh", "ddghtml"], b("https://html.duckduckgo.com/html/?q=%s"))
        add(["b", "bing"], b("https://www.bing.com/search?q=%s"))
        add(["brave", "bs"], b("https://search.brave.com/search?q=%s"))
        add(["sp", "startpage"], b("https://www.startpage.com/do/search?query=%s"))
        add(["kagi", "k"], b("https://kagi.com/search?q=%s"))
        add(["qw", "qwant"], b("https://www.qwant.com/?q=%s"))
        add(["eco", "ecosia"], b("https://www.ecosia.org/search?q=%s"))
        add(["yandex", "ya"], b("https://yandex.com/search/?text=%s"))
        add(["baidu"], b("https://www.baidu.com/s?wd=%s"))
        add(["mojeek"], b("https://www.mojeek.com/search?q=%s"))
        add(["marg", "marginalia"], b("https://search.marginalia.nu/search?query=%s"))
        add(["searx", "searxng"], b("https://searx.be/search?q=%s"))

        // Google verticals
        add(["gi", "gimages", "img"], b("https://www.google.com/search?tbm=isch&q=%s"))
        add(["gn", "gnews"], b("https://news.google.com/search?q=%s"))
        add(["gm", "gmaps", "maps"], b("https://www.google.com/maps/search/%s", "https://www.google.com/maps"))
        add(["gs", "scholar"], b("https://scholar.google.com/scholar?q=%s"))
        add(["gt", "translate"], b("https://translate.google.com/?sl=auto&tl=en&text=%s"))
        add(["gtr"], b("https://trends.google.com/trends/explore?q=%s"))
        add(["gd", "gdrive"], b("https://drive.google.com/drive/search?q=%s"))
        add(["gmail"], b("https://mail.google.com/mail/u/0/#search/%s"))
        add(["gv", "gvideo"], b("https://www.google.com/search?tbm=vid&q=%s"))
        add(["gshop", "gsh"], b("https://www.google.com/search?tbm=shop&q=%s"))
        add(["bi", "bimages"], b("https://www.bing.com/images/search?q=%s"))
        add(["ddgi"], b("https://duckduckgo.com/?ia=images&iax=images&q=%s"))
        add(["osm", "openstreetmap"], b("https://www.openstreetmap.org/search?query=%s"))
        add(["am", "applemaps"], b("https://maps.apple.com/?q=%s"))

        // Knowledge
        add(["w", "wiki", "wikipedia"], b("https://en.wikipedia.org/wiki/Special:Search?search=%s"))
        add(["wde"], b("https://de.wikipedia.org/wiki/Special:Search?search=%s"))
        add(["wfr"], b("https://fr.wikipedia.org/wiki/Special:Search?search=%s"))
        add(["wes"], b("https://es.wikipedia.org/wiki/Special:Search?search=%s"))
        add(["wja"], b("https://ja.wikipedia.org/wiki/Special:Search?search=%s"))
        add(["wt", "wiktionary"], b("https://en.wiktionary.org/wiki/Special:Search?search=%s"))
        add(["wd", "wikidata"], b("https://www.wikidata.org/w/index.php?search=%s"))
        add(["wc", "commons"], b("https://commons.wikimedia.org/w/index.php?search=%s"))
        add(["wq", "wikiquote"], b("https://en.wikiquote.org/wiki/Special:Search?search=%s"))
        add(["wv", "wikivoyage"], b("https://en.wikivoyage.org/wiki/Special:Search?search=%s"))
        add(["wa", "wolfram", "wolframalpha"], b("https://www.wolframalpha.com/input?i=%s"))
        add(["imdb"], b("https://www.imdb.com/find/?q=%s"))
        add(["rt", "rottentomatoes"], b("https://www.rottentomatoes.com/search?search=%s"))
        add(["lb", "letterboxd"], b("https://letterboxd.com/search/%s/"))
        add(["tmdb"], b("https://www.themoviedb.org/search?query=%s"))
        add(["gr", "goodreads"], b("https://www.goodreads.com/search?q=%s"))
        add(["ol", "openlibrary"], b("https://openlibrary.org/search?q=%s"))
        add(["arxiv"], b("https://arxiv.org/search/?query=%s&searchtype=all"))
        add(["pubmed", "pm"], b("https://pubmed.ncbi.nlm.nih.gov/?term=%s"))
        add(["ss", "semanticscholar"], b("https://www.semanticscholar.org/search?q=%s"))
        add(["archive", "ia"], b("https://archive.org/search?query=%s"))
        add(["wb", "wayback"], b("https://web.archive.org/web/*/%s", "https://web.archive.org/"))
        add(["etym", "etymonline"], b("https://www.etymonline.com/search?q=%s"))
        add(["mw", "merriam"], b("https://www.merriam-webster.com/dictionary/%s"))
        add(["dict", "dictionary"], b("https://www.dictionary.com/browse/%s"))
        add(["thes", "thesaurus"], b("https://www.thesaurus.com/browse/%s"))
        add(["ud", "urban"], b("https://www.urbandictionary.com/define.php?term=%s"))
        add(["oed", "cambridge"], b("https://dictionary.cambridge.org/search/english/direct/?q=%s"))
        add(["dl", "deepl"], b("https://www.deepl.com/translator#auto/en/%s"))
        add(["reverso"], b("https://context.reverso.net/translation/english-french/%s"))
        add(["xkcd"], b("https://www.google.com/search?q=site%3Axkcd.com+%s"))

        // Code
        add(["gh", "github"], b("https://github.com/search?q=%s&type=repositories"))
        add(["ghc", "ghcode"], b("https://github.com/search?q=%s&type=code"))
        add(["ghi", "ghissues"], b("https://github.com/search?q=%s&type=issues"))
        add(["gl", "gitlab"], b("https://gitlab.com/search?search=%s"))
        add(["cb", "codeberg"], b("https://codeberg.org/explore/repos?q=%s"))
        add(["so", "stackoverflow"], b("https://stackoverflow.com/search?q=%s"))
        add(["se", "stackexchange"], b("https://stackexchange.com/search?q=%s"))
        add(["su", "superuser"], b("https://superuser.com/search?q=%s"))
        add(["au", "askubuntu"], b("https://askubuntu.com/search?q=%s"))
        add(["mdn"], b("https://developer.mozilla.org/en-US/search?q=%s"))
        add(["caniuse", "ciu"], b("https://caniuse.com/?search=%s"))
        add(["npm"], b("https://www.npmjs.com/search?q=%s"))
        add(["pypi", "pip"], b("https://pypi.org/search/?q=%s"))
        add(["crates", "crate"], b("https://crates.io/search?q=%s"))
        add(["rustdoc", "docsrs"], b("https://docs.rs/releases/search?query=%s"))
        add(["rust", "rs"], b("https://doc.rust-lang.org/std/?search=%s"))
        add(["godoc", "pkg", "go"], b("https://pkg.go.dev/search?q=%s"))
        add(["hackage", "hoogle"], b("https://hoogle.haskell.org/?hoogle=%s"))
        add(["hex"], b("https://hex.pm/packages?search=%s"))
        add(["gem", "rubygems"], b("https://rubygems.org/search?query=%s"))
        add(["nuget"], b("https://www.nuget.org/packages?q=%s"))
        add(["mvn", "maven"], b("https://central.sonatype.com/search?q=%s"))
        add(["brew", "homebrew"], b("https://formulae.brew.sh/formula/%s", "https://formulae.brew.sh/"))
        add(["nixpkgs", "nix", "np"], b("https://search.nixos.org/packages?channel=unstable&query=%s"))
        add(["nixopt", "no"], b("https://search.nixos.org/options?channel=unstable&query=%s"))
        add(["nixwiki"], b("https://wiki.nixos.org/w/index.php?search=%s"))
        add(["hm", "homemanager"], b("https://home-manager-options.extranix.com/?query=%s"))
        add(["aur"], b("https://aur.archlinux.org/packages?K=%s"))
        add(["arch", "archwiki", "aw"], b("https://wiki.archlinux.org/index.php?search=%s"))
        add(["archpkg"], b("https://archlinux.org/packages/?q=%s"))
        add(["debian", "deb"], b("https://packages.debian.org/search?keywords=%s"))
        add(["ubuntu"], b("https://packages.ubuntu.com/search?keywords=%s"))
        add(["dh", "dockerhub", "docker"], b("https://hub.docker.com/search?q=%s"))
        add(["swift"], b("https://developer.apple.com/search/?q=%s"))
        add(["apple", "appledev", "adev"], b("https://developer.apple.com/search/?q=%s"))
        add(["py", "python"], b("https://docs.python.org/3/search.html?q=%s"))
        add(["php"], b("https://www.php.net/search.php?pattern=%s"))
        add(["cpp", "cppref"], b("https://duckduckgo.com/?q=site%3Aen.cppreference.com+%s"))
        add(["man"], b("https://man.archlinux.org/search?q=%s"))
        add(["tldr"], b("https://tldr.inbrowser.app/pages/common/%s", "https://tldr.inbrowser.app/"))
        add(["regex", "regex101"], b("https://regex101.com/", "https://regex101.com/"))
        add(["hn", "hackernews"], b("https://hn.algolia.com/?q=%s", "https://news.ycombinator.com/"))
        add(["lobsters", "lob"], b("https://lobste.rs/search?q=%s", "https://lobste.rs/"))
        add(["sg", "sourcegraph"], b("https://sourcegraph.com/search?q=%s"))
        add(["grep", "grepapp"], b("https://grep.app/search?q=%s"))
        add(["hf", "huggingface"], b("https://huggingface.co/search/full-text?q=%s"))
        add(["pwc", "paperswithcode"], b("https://paperswithcode.com/search?q=%s"))
        add(["cve"], b("https://www.cve.org/CVERecord/SearchResults?query=%s"))
        add(["shodan"], b("https://www.shodan.io/search?query=%s"))
        add(["whois"], b("https://who.is/whois/%s", "https://who.is/"))
        add(["dns"], b("https://dnschecker.org/#A/%s", "https://dnschecker.org/"))
        add(["crt", "crtsh"], b("https://crt.sh/?q=%s"))
        add(["ssl", "ssllabs"], b("https://www.ssllabs.com/ssltest/analyze.html?d=%s"))
        add(["dw", "downdetector"], b("https://downdetector.com/search/?q=%s"))

        // Social, video, forums
        add(["r", "reddit"], b("https://www.reddit.com/search/?q=%s"))
        add(["sr", "subreddit"], b("https://www.reddit.com/r/%s", "https://www.reddit.com/"))
        add(["oldr", "oldreddit"], b("https://old.reddit.com/search?q=%s"))
        add(["yt", "youtube"], b("https://www.youtube.com/results?search_query=%s"))
        add(["ytm", "ytmusic"], b("https://music.youtube.com/search?q=%s"))
        add(["vimeo"], b("https://vimeo.com/search?q=%s"))
        add(["twitch", "tw"], b("https://www.twitch.tv/search?term=%s"))
        add(["x", "twitter"], b("https://x.com/search?q=%s"))
        add(["bsky", "bluesky"], b("https://bsky.app/search?q=%s"))
        add(["masto", "mastodon"], b("https://mastodon.social/search?q=%s"))
        add(["ig", "instagram"], b("https://www.instagram.com/explore/search/keyword/?q=%s"))
        add(["fb", "facebook"], b("https://www.facebook.com/search/top?q=%s"))
        add(["li", "linkedin"], b("https://www.linkedin.com/search/results/all/?keywords=%s"))
        add(["tt", "tiktok"], b("https://www.tiktok.com/search?q=%s"))
        add(["pin", "pinterest"], b("https://www.pinterest.com/search/pins/?q=%s"))
        add(["tumblr"], b("https://www.tumblr.com/search/%s"))
        add(["quora"], b("https://www.quora.com/search?q=%s"))
        add(["medium"], b("https://medium.com/search?q=%s"))
        add(["substack"], b("https://substack.com/search/%s"))
        add(["ph", "producthunt"], b("https://www.producthunt.com/search?q=%s"))
        add(["discord"], b("https://discord.com/servers?query=%s"))
        add(["spotify", "spot"], b("https://open.spotify.com/search/%s"))
        add(["sc", "soundcloud"], b("https://soundcloud.com/search?q=%s"))
        add(["bc", "bandcamp"], b("https://bandcamp.com/search?q=%s"))
        add(["genius", "lyrics"], b("https://genius.com/search?q=%s"))
        add(["discogs"], b("https://www.discogs.com/search/?q=%s"))
        add(["rym"], b("https://rateyourmusic.com/search?searchterm=%s"))
        add(["mb", "musicbrainz"], b("https://musicbrainz.org/search?type=artist&query=%s"))
        add(["lastfm", "lfm"], b("https://www.last.fm/search?q=%s"))
        add(["steam"], b("https://store.steampowered.com/search/?term=%s"))
        add(["protondb"], b("https://www.protondb.com/search?q=%s"))
        add(["gog"], b("https://www.gog.com/en/games?query=%s"))
        add(["itch"], b("https://itch.io/search?q=%s"))
        add(["mal", "myanimelist"], b("https://myanimelist.net/search/all?q=%s"))
        add(["anilist"], b("https://anilist.co/search/anime?search=%s"))

        // Shopping
        add(["a", "amazon"], b("https://www.amazon.com/s?k=%s"))
        add(["auk", "amazonuk"], b("https://www.amazon.co.uk/s?k=%s"))
        add(["aau", "amazonau"], b("https://www.amazon.com.au/s?k=%s"))
        add(["ade", "amazonde"], b("https://www.amazon.de/s?k=%s"))
        add(["eb", "ebay"], b("https://www.ebay.com/sch/i.html?_nkw=%s"))
        add(["ebau"], b("https://www.ebay.com.au/sch/i.html?_nkw=%s"))
        add(["ebuk"], b("https://www.ebay.co.uk/sch/i.html?_nkw=%s"))
        add(["etsy"], b("https://www.etsy.com/search?q=%s"))
        add(["ali", "aliexpress"], b("https://www.aliexpress.com/wholesale?SearchText=%s"))
        add(["walmart", "wm"], b("https://www.walmart.com/search?q=%s"))
        add(["bestbuy", "bby"], b("https://www.bestbuy.com/site/searchpage.jsp?st=%s"))
        add(["newegg"], b("https://www.newegg.com/p/pl?d=%s"))
        add(["camel", "ccc"], b("https://camelcamelcamel.com/search?sq=%s"))
        add(["pcpp", "pcpartpicker"], b("https://pcpartpicker.com/search/?q=%s"))
        add(["gumtree"], b("https://www.gumtree.com.au/s-%s/k0", "https://www.gumtree.com.au/"))
        add(["jbhifi", "jb"], b("https://www.jbhifi.com.au/search?query=%s"))
        add(["sa", "staticice"], b("https://www.staticice.com.au/cgi-bin/search.cgi?q=%s"))
        add(["appstore", "mas"], b("https://www.apple.com/us/search/%s?src=globalnav", "https://apps.apple.com/"))

        // Reference & everyday
        add(["weather"], b("https://wttr.in/%s", "https://wttr.in/"))
        add(["yelp"], b("https://www.yelp.com/search?find_desc=%s"))
        add(["ta", "tripadvisor"], b("https://www.tripadvisor.com/Search?q=%s"))
        add(["flights", "gf"], b("https://www.google.com/travel/flights?q=%s"))
        add(["airbnb"], b("https://www.airbnb.com/s/%s/homes", "https://www.airbnb.com/"))
        add(["booking"], b("https://www.booking.com/searchresults.html?ss=%s"))
        add(["xe", "currency"], b("https://www.xe.com/currencyconverter/convert/?Amount=1&From=%s", "https://www.xe.com/"))
        add(["tv", "tradingview"], b("https://www.tradingview.com/search/?query=%s"))
        add(["yf", "yahoofinance"], b("https://finance.yahoo.com/lookup?s=%s"))
        add(["cmc", "coinmarketcap"], b("https://coinmarketcap.com/search/?q=%s"))
        add(["cg", "coingecko"], b("https://www.coingecko.com/en/search?query=%s"))
        add(["es", "etherscan"], b("https://etherscan.io/search?q=%s"))
        add(["recipe", "allrecipes"], b("https://www.allrecipes.com/search?q=%s"))
        add(["news"], b("https://news.google.com/search?q=%s"))
        add(["bbc"], b("https://www.bbc.co.uk/search?q=%s"))
        add(["guardian"], b("https://www.theguardian.com/search?q=%s", "https://www.theguardian.com/"))
        add(["nyt"], b("https://www.nytimes.com/search?query=%s"))
        add(["abc"], b("https://www.abc.net.au/news/search?query=%s"))
        add(["perplexity", "pplx"], b("https://www.perplexity.ai/search?q=%s"))
        add(["claude"], b("https://claude.ai/new?q=%s"))
        add(["chatgpt", "gpt"], b("https://chatgpt.com/?q=%s"))
        add(["ddgai", "duckai"], b("https://duck.ai/?q=%s"))
        add(["emoji", "emojipedia"], b("https://emojipedia.org/search?q=%s"))
        add(["fonts", "gfonts"], b("https://fonts.google.com/?query=%s"))
        add(["unsplash"], b("https://unsplash.com/s/photos/%s"))
        add(["icons", "iconify"], b("https://icones.js.org/collection/all?s=%s"))
        add(["dribbble"], b("https://dribbble.com/search/%s"))
        add(["behance"], b("https://www.behance.net/search/projects?search=%s"))
        add(["figma"], b("https://www.figma.com/community/search?query=%s"))
        return table
    }()
}
