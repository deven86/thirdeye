import SwiftUI

/// The Pro mode block on the Settings screen: the main switch and, when it is on, the way into its parts.
struct ProSettingsSection: View {
    @Environment(AppSettings.self) private var settings

    private var partsOn: Int {
        [settings.proCharges, settings.proSizing, settings.proPlan, settings.proWatch, settings.proRanking, settings.proMarket,
         settings.proShadow, settings.proInvest, settings.proStages, settings.proReuse].filter { $0 }.count
    }

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: $settings.proMode.animation()) {
                Label {
                    HStack(spacing: 6) {
                        Text("Pro mode")
                        ProBadge()
                    }
                } icon: {
                    Image(systemName: "shield.lefthalf.filled")
                }
            }
            if settings.proMode {
                NavigationLink {
                    ProSettingsView()
                } label: {
                    LabeledContent {
                        Text("\(partsOn) of 10 on")
                    } label: {
                        Label("Pro settings", systemImage: "slider.horizontal.3")
                    }
                }
            }
        } header: {
            Text("Pro mode")
        } footer: {
            Text(settings.proMode
                 ? "Extra safety rules, checked against 15 years of NIFTY 200 daily prices: real charges on every plan, a wider stop with one target, sizing that follows the grade and the market, stocks ranked by 12-month strength, and steadier chart stages. Everything it adds carries the PRO mark. Turn it off at any time to go back to the normal app."
                 : "Off — Third Eye works exactly as before. Turn on for extra safety rules that were checked against 15 years of NIFTY 200 prices.")
        }
    }
}

/// Every Pro part with its own switch. Each row carries the PRO mark.
struct ProSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ShadowStore.self) private var shadow
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var settings = settings
        Form { Group {
            Section {
                ProToggle(title: "Charges on every plan",
                          detail: "Brokerage, taxes and the DP charge in rupees and as a share of your risk; a warning above 15%.",
                          systemImage: "indianrupeesign.circle", isOn: $settings.proCharges)
                ProToggle(title: "Sizing by grade and market",
                          detail: "The suggested quantity uses the same reductions as the What-to-do card, and can use your Upstox account value.",
                          systemImage: "scalemass", isOn: $settings.proSizing)
            } header: {
                Text("Money")
            } footer: {
                Text("Charges use Upstox's price list for NSE/BSE shares (₹20 an order, STT, stamp duty, exchange and SEBI fees, GST, ₹20 DP charge on each day you sell). Fills without fees get the estimate, marked “est.”; fees you typed are never changed, and turning this off removes the estimates again. In fixed charges alone, a five-step plan sold on five days costs about ₹260; one buy and one sell cost about ₹70.")
            }

            Section {
                ProToggle(title: "Tested plan shape",
                          detail: "Stop never closer than 1.5 ATR, one target at 2R, up to 8 weeks, no early “too slow” exit.",
                          systemImage: "flag.checkered", isOn: $settings.proPlan.animation())
                if settings.proPlan {
                    Picker(selection: $settings.proLadder) {
                        ForEach(ProLadder.allCases) { Text($0.title).tag($0) }
                    } label: {
                        Label("Taking profit", systemImage: "arrow.up.right.circle")
                    }
                }
                ProToggle(title: "A level breaks only on a close",
                          detail: "A dip under key support during the day is a note; “Broken” waits for the close.",
                          systemImage: "eye", isOn: $settings.proWatch)
            } header: {
                Text("Trade plan and watch")
            } footer: {
                Text("In the test, the five-step ladder with a 1.5-ATR stop and a two-week limit ended about level before charges: 39% of trades stopped out before the first target and only 16% reached 2R. Taking everything at 2R did a little better and costs one sell instead of five; wider stops and more time helped; moving the stop to breakeven at +1R hurt. About half of the intraday dips under support closed back above it. Used for Swing, Positional and Equal-weight plans (daily charts); Scalp/Intraday and Long-term keep the classic plan. New analyses only — plans you already have keep their own rules.")
            }

            Section {
                ProToggle(title: "Rank by 12-month strength",
                          detail: "India scans shortlist from the strongest stocks in an uptrend instead of the chart score.",
                          systemImage: "chart.line.uptrend.xyaxis", isOn: $settings.proRanking)
                ProToggle(title: "True market line",
                          detail: "Counts every stock scanned, adds NIFTY's own trend, and halves the size while NIFTY is below its 50-day average.",
                          systemImage: "globe.asia.australia", isOn: $settings.proMarket)
                ProToggle(title: "Shadow tracking",
                          detail: "Records the top 5 of both rankings on paper and grades them against NIFTY.",
                          systemImage: "person.2.badge.gearshape", isOn: $settings.proShadow)
                ProToggle(title: "Monthly investment list",
                          detail: "The 15 strongest NIFTY 200 stocks, with a fundamentals check when you ask for one.",
                          systemImage: "list.star", isOn: $settings.proInvest)
                if settings.proInvest {
                    NavigationLink {
                        InvestmentListView()
                    } label: {
                        Label("Open the investment list", systemImage: "arrow.right.circle")
                    }
                }
            } header: {
                Text("Choosing stocks")
            } footer: {
                Text("Over 15 years the chart score's top 15 beat the average stock by 0.03% in the next 10 trading days — nothing. The top 15 by 12-month strength beat it by 0.56%, in each third of the period. It is a tilt, not a promise: NSE's own Nifty200 Momentum 30 index fell about 9% in the year to October 2026. The market line fixes a counting error (a long-only scan only counted rising stocks, so it nearly always said “broadly rising”). The half size in a weak market rests on thinner evidence, so it reduces the size and never blocks a trade. Shadow tracking has recorded \(shadow.picks.count) picks so far (Home → Report card).")
            }

            Section {
                ProToggle(title: "Stage facts and steadier scores",
                          detail: "Adds the facts that mattered, treats candle patterns as information only, uses finished bars, and takes the middle of three runs for the chart stages.",
                          systemImage: "square.stack.3d.up", isOn: $settings.proStages)
                ProToggle(title: "Keep slow stages longer",
                          detail: "Leadership and long-term history are reused for a month, the sector for a week.",
                          systemImage: "arrow.uturn.backward.circle", isOn: $settings.proReuse)
            } header: {
                Text("The ten stages")
            } footer: {
                Text("Candle patterns were right 51.7% of the time against a 52.3% base rate — no better than chance — so they stop counting as signals. The daily and short-term stages are told about 12-month strength, the uptrend, distance from the high, stretch, room to resistance and the market instead. Stages 5, 6 and 9 run three times and the middle score counts, because one answer alone moved by several points on the same data; this adds a little cost and about a minute. Positional and Long-term analyses also collect fundamentals (growth, return on equity, debt, valuation, pledged shares). Longer reuse follows your “Reuse news & context” setting: if that is Off, nothing is reused.")
            }

            Section("Good to know") {
                note("With Pro off, Third Eye behaves exactly as version 0.18.4.", "arrow.uturn.left")
                note("Each analysis remembers which Pro parts were on, and says so at the bottom of its report.", "doc.text.magnifyingglass")
                note("The tests used daily prices of 196 NIFTY 200 shares from 2011 to November 2026. They did not test the AI stages themselves, and past results do not promise future ones.", "exclamationmark.shield")
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Pro settings")
    }

    private func note(_ text: String, _ systemImage: String) -> some View {
        Label(text, systemImage: systemImage).font(.callout).foregroundStyle(palette.textSecondary)
    }
}
