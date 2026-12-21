import SwiftUI

struct FilmArtworkSettingsPage: View {
    @AppStorage("filmArtwork.choices") private var choices = "{}"
    @AppStorage("filmArtwork.alternate") private var alternate = false
    @State private var query = ""
    @State private var customOnly = false
    @State private var kind = 0
    @State private var brand = ""
    @State private var editing: String?

    private var saved: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(choices.utf8))) ?? [:]
    }

    private func maker(_ stock: Stock) -> String {
        String(stock.name.prefix { !$0.isWhitespace })
    }

    private var matches: [Stock] {
        let overrides = saved
        return StockCatalog.shared.films.filter { stock in
            (query.isEmpty || stock.name.localizedCaseInsensitiveContains(query))
                && (!customOnly || overrides[stock.id] != nil)
                && (brand.isEmpty || maker(stock) == brand)
                && (kind == 0 || (kind == 1 && !stock.isPositive && !stock.isMonochrome)
                    || (kind == 2 && stock.isPositive && !stock.isMonochrome)
                    || (kind == 3 && stock.isMonochrome))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup(L("Default cover", zh: "默认封面")) {
                SettingsToggle(label: L("Prefer alternate covers", zh: "优先使用第二版封面"), isOn: $alternate)
                Text(L("Only the artwork changes. Custom choices take priority.",
                       zh: "只改变封面外观，不影响显影。单独指定的封面优先。"))
                    .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
            }
            HStack {
                TextField(L("Search film", zh: "搜索胶片名称"), text: $query)
                    .textFieldStyle(.roundedBorder)
                Picker(L("Brand", zh: "品牌"), selection: $brand) {
                    Text(L("All brands", zh: "全部品牌")).tag("")
                    ForEach(Set(StockCatalog.shared.films.map(maker)).sorted(), id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 135)
                Toggle(L("Custom only", zh: "仅自定义"), isOn: $customOnly)
            }
            Picker(L("Film type", zh: "胶片类型"), selection: $kind) {
                Text(L("All", zh: "全部")).tag(0)
                Text(L("Color negative", zh: "彩色负片")).tag(1)
                Text(L("Slide", zh: "反转片")).tag(2)
                Text(L("Black & white", zh: "黑白胶片")).tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            let stocks = matches
            if stocks.isEmpty {
                ContentUnavailableView(L("No matching films", zh: "没有符合条件的胶片"), systemImage: "film")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14)], spacing: 14) {
                ForEach(stocks) { stock in
                    let variants = FilmArtwork.variants(for: stock.id)
                    let selected = FilmArtwork.selected(for: stock.id, choices: choices, alternate: alternate)
                    Button { editing = stock.id } label: {
                        VStack(spacing: 7) {
                            FilmArtworkImage(artwork: selected, name: stock.name).frame(height: 96)
                            Text(stock.name).font(.system(size: 13, weight: .medium))
                                .lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                            Text(variants.isEmpty ? L("Unavailable", zh: "暂无封面") :
                                 saved[stock.id] == nil ? L("Default", zh: "跟随默认") : L("Custom", zh: "已自定义"))
                                .font(.system(size: 12))
                                .foregroundStyle(saved[stock.id] == nil ? Theme.secondaryText : Theme.accent)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain).disabled(variants.isEmpty)
                    .popover(isPresented: Binding(get: { editing == stock.id }, set: { if !$0 { editing = nil } })) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(stock.name).font(.headline)
                            ScrollView(.horizontal) {
                                HStack(alignment: .top, spacing: 12) {
                                    ForEach(variants) { art in
                                        Button { choose(art.id, for: stock.id) } label: {
                                            VStack {
                                                FilmArtworkImage(artwork: art, name: stock.name)
                                                    .frame(width: 100, height: 100)
                                                    .overlay(RoundedRectangle(cornerRadius: 5)
                                                        .stroke(selected?.id == art.id ? Theme.accent : .clear, lineWidth: 2))
                                                Text(art.title).font(.system(size: 12)).frame(width: 100)
                                            }
                                        }.buttonStyle(.plain).accessibilityAddTraits(selected?.id == art.id ? .isSelected : [])
                                    }
                                }.padding(3)
                            }.frame(width: min(450, CGFloat(variants.count) * 112))
                            Button(L("Follow default", zh: "跟随默认")) { choose(nil, for: stock.id) }
                        }.padding(18)
                    }
                }
            }
        }
    }

    private func choose(_ id: String?, for stock: String) {
        var next = saved
        next[stock] = id
        if let data = try? JSONEncoder().encode(next), let json = String(data: data, encoding: .utf8) { choices = json }
        editing = nil
    }
}
