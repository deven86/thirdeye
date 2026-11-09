import Foundation

/// Which NSE list the India hot-trades scan covers. The lists are the index members as published
/// (NIFTY 50 and NIFTY Next 50 as of the March 2026 review; the rest of NIFTY 200 from the November 2026 weights).
/// Symbols Upstox doesn't list are skipped and shown in the scan details; new listings without 250 days of
/// history are skipped by the screen as before.
nonisolated enum IndiaUniverse: String, CaseIterable, Identifiable, Codable, Sendable {
    case nifty50, nifty100, nifty200

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nifty50: "NIFTY 50"
        case .nifty100: "NIFTY 100"
        case .nifty200: "NIFTY 200"
        }
    }

    var symbols: [String] {
        switch self {
        case .nifty50: Self.nifty50
        case .nifty100: Self.nifty50 + Self.next50
        case .nifty200: Self.nifty50 + Self.next50 + Self.rest200
        }
    }

    static let nifty50 = [
        "ADANIENT", "ADANIPORTS", "APOLLOHOSP", "ASIANPAINT", "AXISBANK", "BAJAJ-AUTO", "BAJFINANCE", "BAJAJFINSV", "BEL",
        "BHARTIARTL", "CIPLA", "COALINDIA", "DRREDDY", "EICHERMOT", "ETERNAL", "GRASIM", "HCLTECH", "HDFCBANK", "HDFCLIFE",
        "HINDALCO", "HINDUNILVR", "ICICIBANK", "INDIGO", "INFY", "ITC", "JIOFIN", "JSWSTEEL", "KOTAKBANK", "LT", "M&M",
        "MARUTI", "MAXHEALTH", "NESTLEIND", "NTPC", "ONGC", "POWERGRID", "RELIANCE", "SBILIFE", "SHRIRAMFIN", "SBIN",
        "SUNPHARMA", "TCS", "TATACONSUM", "TMPV", "TATASTEEL", "TECHM", "TITAN", "TRENT", "ULTRACEMCO", "WIPRO"
    ]

    static let next50 = [
        "ABB", "ADANIENSOL", "ADANIGREEN", "ADANIPOWER", "AMBUJACEM", "BAJAJHLDNG", "BANKBARODA", "BPCL", "BRITANNIA",
        "BOSCHLTD", "CANBK", "CGPOWER", "CHOLAFIN", "CUMMINSIND", "DIVISLAB", "DLF", "DMART", "GAIL", "GODREJCP", "HDFCAMC",
        "HAL", "HINDZINC", "HYUNDAI", "INDHOTEL", "IOC", "IRFC", "JINDALSTEL", "LODHA", "LTM", "MAZDOCK", "MUTHOOTFIN",
        "PIDILITIND", "PFC", "PNB", "RECLTD", "MOTHERSON", "SHREECEM", "SIEMENS", "ENRIN", "SOLARINDS", "TATACAP", "TMCV",
        "TATAPOWER", "TORNTPHARM", "TVSMOTOR", "UNIONBANK", "UNITDSPR", "VBL", "VEDL", "ZYDUSLIFE"
    ]

    /// NIFTY 200 members that are not in NIFTY 100.
    static let rest200 = [
        "LICI", "BSE", "GROWW", "IDEA", "LAURUSLABS", "INDIANB", "POWERINDIA", "LENSKART", "POLYCAB", "MARICO", "PAYTM",
        "MEESHO", "MANKIND", "ABCAPITAL", "HEROMOTOCO", "AUROPHARMA", "GMRAIRPORT", "GVT&D", "NYKAA", "ASHOKLEY", "INDUSTOWER",
        "PERSISTENT", "JSWENERGY", "LUPIN", "COFORGE", "MCX", "OFSS", "FEDERALBNK", "BHARATFORG", "ICICIGI", "HINDPETRO",
        "NHPC", "NAUKRI", "DIXON", "PHOENIXLTD", "GLENMARK", "SRF", "HAVELLS", "OIL", "SAIL", "WAAREEENER", "AUBANK",
        "INDUSINDBK", "MOTILALOFS", "PRESTIGE", "LTF", "MAHABANK", "IDFCFIRSTB", "DABUR", "BANKINDIA", "OBEROIRLTY", "ATGL",
        "KALYANKJIL", "NMDC", "RADICO", "APLAPOLLO", "NATIONALUM", "BIOCON", "APARINDS", "FORTIS", "SBICARD", "GODREJPROP",
        "YESBANK", "SUZLON", "MRF", "SWIGGY", "360ONE", "TATACOMM", "PATANJALI", "MPHASIS", "COLPAL", "UPL", "POLICYBZR",
        "MFSL", "VMM", "TIINDIA", "RVNL", "SUPREMEIND", "HINDCOPPER", "BDL", "PAGEIND", "PREMIERENE", "M&MFIN", "KEI", "IRCTC",
        "VOLTAS", "ASTRAL", "CONCOR", "COCHINSHIP", "NLCINDIA", "IREDA", "EXIDEIND", "BLUESTARCO", "LICHSGFIN", "JUBLFOOD",
        "GODFRYPHLP", "PIIND", "ALKEM", "ICICIPRULI", "TORNTPOWER", "SONACOMS", "PETRONET"
    ]

    /// Sector of every listed share, used for the 2-trades-per-sector limit.
    static let sectors: [String: String] = [
        "ADANIENT": "Infrastructure", "ADANIPORTS": "Infrastructure", "APOLLOHOSP": "Healthcare", "ASIANPAINT": "Consumer",
        "AXISBANK": "Banks", "BAJAJ-AUTO": "Auto", "BAJFINANCE": "Finance", "BAJAJFINSV": "Finance", "BEL": "Defence",
        "BHARTIARTL": "Telecom", "CIPLA": "Pharma", "COALINDIA": "Energy", "DRREDDY": "Pharma", "EICHERMOT": "Auto",
        "ETERNAL": "Internet", "GRASIM": "Cement", "HCLTECH": "IT", "HDFCBANK": "Banks", "HDFCLIFE": "Insurance",
        "HINDALCO": "Metals", "HINDUNILVR": "FMCG", "ICICIBANK": "Banks", "INDIGO": "Aviation", "INFY": "IT", "ITC": "FMCG",
        "JIOFIN": "Finance", "JSWSTEEL": "Metals", "KOTAKBANK": "Banks", "LT": "Infrastructure", "M&M": "Auto",
        "MARUTI": "Auto", "MAXHEALTH": "Healthcare", "NESTLEIND": "FMCG", "NTPC": "Power", "ONGC": "Energy",
        "POWERGRID": "Power", "RELIANCE": "Energy", "SBILIFE": "Insurance", "SHRIRAMFIN": "Finance", "SBIN": "Banks",
        "SUNPHARMA": "Pharma", "TCS": "IT", "TATACONSUM": "FMCG", "TMPV": "Auto", "TATASTEEL": "Metals", "TECHM": "IT",
        "TITAN": "Consumer", "TRENT": "Retail", "ULTRACEMCO": "Cement", "WIPRO": "IT", "ABB": "Capital goods",
        "ADANIENSOL": "Power", "ADANIGREEN": "Power", "ADANIPOWER": "Power", "AMBUJACEM": "Cement", "BAJAJHLDNG": "Finance",
        "BANKBARODA": "Banks", "BPCL": "Energy", "BRITANNIA": "FMCG", "BOSCHLTD": "Auto", "CANBK": "Banks",
        "CGPOWER": "Capital goods", "CHOLAFIN": "Finance", "CUMMINSIND": "Capital goods", "DIVISLAB": "Pharma",
        "DLF": "Realty", "DMART": "Retail", "GAIL": "Energy", "GODREJCP": "FMCG", "HDFCAMC": "Finance", "HAL": "Defence",
        "HINDZINC": "Metals", "HYUNDAI": "Auto", "INDHOTEL": "Hotels", "IOC": "Energy", "IRFC": "Finance",
        "JINDALSTEL": "Metals", "LODHA": "Realty", "LTM": "IT", "MAZDOCK": "Defence", "MUTHOOTFIN": "Finance",
        "PIDILITIND": "Chemicals", "PFC": "Finance", "PNB": "Banks", "RECLTD": "Finance", "MOTHERSON": "Auto",
        "SHREECEM": "Cement", "SIEMENS": "Capital goods", "ENRIN": "Capital goods", "SOLARINDS": "Chemicals",
        "TATACAP": "Finance", "TMCV": "Auto", "TATAPOWER": "Power", "TORNTPHARM": "Pharma", "TVSMOTOR": "Auto",
        "UNIONBANK": "Banks", "UNITDSPR": "FMCG", "VBL": "FMCG", "VEDL": "Metals", "ZYDUSLIFE": "Pharma", "LICI": "Insurance",
        "BSE": "Finance", "GROWW": "Finance", "IDEA": "Telecom", "LAURUSLABS": "Pharma", "INDIANB": "Banks",
        "POWERINDIA": "Capital goods", "LENSKART": "Retail", "POLYCAB": "Capital goods", "MARICO": "FMCG", "PAYTM": "Internet",
        "MEESHO": "Internet", "MANKIND": "Pharma", "ABCAPITAL": "Finance", "HEROMOTOCO": "Auto", "AUROPHARMA": "Pharma",
        "GMRAIRPORT": "Infrastructure", "GVT&D": "Capital goods", "NYKAA": "Internet", "ASHOKLEY": "Auto",
        "INDUSTOWER": "Telecom", "PERSISTENT": "IT", "JSWENERGY": "Power", "LUPIN": "Pharma", "COFORGE": "IT",
        "MCX": "Finance", "OFSS": "IT", "FEDERALBNK": "Banks", "BHARATFORG": "Auto", "ICICIGI": "Insurance",
        "HINDPETRO": "Energy", "NHPC": "Power", "NAUKRI": "Internet", "DIXON": "Consumer", "PHOENIXLTD": "Realty",
        "GLENMARK": "Pharma", "SRF": "Chemicals", "HAVELLS": "Consumer", "OIL": "Energy", "SAIL": "Metals",
        "WAAREEENER": "Power", "AUBANK": "Banks", "INDUSINDBK": "Banks", "MOTILALOFS": "Finance", "PRESTIGE": "Realty",
        "LTF": "Finance", "MAHABANK": "Banks", "IDFCFIRSTB": "Banks", "DABUR": "FMCG", "BANKINDIA": "Banks",
        "OBEROIRLTY": "Realty", "ATGL": "Energy", "KALYANKJIL": "Consumer", "NMDC": "Metals", "RADICO": "FMCG",
        "APLAPOLLO": "Metals", "NATIONALUM": "Metals", "BIOCON": "Pharma", "APARINDS": "Capital goods", "FORTIS": "Healthcare",
        "SBICARD": "Finance", "GODREJPROP": "Realty", "YESBANK": "Banks", "SUZLON": "Power", "MRF": "Auto",
        "SWIGGY": "Internet", "360ONE": "Finance", "TATACOMM": "Telecom", "PATANJALI": "FMCG", "MPHASIS": "IT",
        "COLPAL": "FMCG", "UPL": "Chemicals", "POLICYBZR": "Internet", "MFSL": "Insurance", "VMM": "Retail", "TIINDIA": "Auto",
        "RVNL": "Infrastructure", "SUPREMEIND": "Chemicals", "HINDCOPPER": "Metals", "BDL": "Defence", "PAGEIND": "Consumer",
        "PREMIERENE": "Power", "M&MFIN": "Finance", "KEI": "Capital goods", "IRCTC": "Hotels", "VOLTAS": "Consumer",
        "ASTRAL": "Chemicals", "CONCOR": "Infrastructure", "COCHINSHIP": "Defence", "NLCINDIA": "Power", "IREDA": "Finance",
        "EXIDEIND": "Auto", "BLUESTARCO": "Consumer", "LICHSGFIN": "Finance", "JUBLFOOD": "Hotels", "GODFRYPHLP": "FMCG",
        "PIIND": "Chemicals", "ALKEM": "Pharma", "ICICIPRULI": "Insurance", "TORNTPOWER": "Power", "SONACOMS": "Auto",
        "PETRONET": "Energy",
    ]
}
