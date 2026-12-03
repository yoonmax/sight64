import Foundation

/// One parsed `info` line, in UCI's own side-to-move perspective.
public struct UCIInfo: Sendable, Equatable {
    public var depth: Int?
    public var selectiveDepth: Int?
    public var multipv: Int = 1
    public var centipawns: Int?
    public var mate: Int?
    public var lowerBound = false
    public var upperBound = false
    public var wdl: (Int, Int, Int)?
    public var nodes: Int?
    public var nodesPerSecond: Int?
    public var timeMilliseconds: Int?
    public var tablebaseHits: Int?
    public var pv: [String] = []
    public var currentMove: String?
    public var string: String?

    public var hasScore: Bool { centipawns != nil || mate != nil }

    public static func == (a: UCIInfo, b: UCIInfo) -> Bool {
        a.depth == b.depth && a.multipv == b.multipv && a.centipawns == b.centipawns && a.mate == b.mate
            && a.pv == b.pv && a.nodes == b.nodes && a.lowerBound == b.lowerBound && a.upperBound == b.upperBound
            && a.wdl?.0 == b.wdl?.0 && a.wdl?.1 == b.wdl?.1 && a.wdl?.2 == b.wdl?.2
    }

    /// Converts the side-to-move score to White's perspective.
    public func score(sideToMove: PieceColor) -> EngineScore? {
        let flip = sideToMove == .black ? -1 : 1
        if let m = mate { return .mate(m * flip) }
        if let cp = centipawns { return .centipawns(cp * flip) }
        return nil
    }

    public func whitePerspectiveWDL(sideToMove: PieceColor) -> WinDrawLoss? {
        guard let (w, d, l) = wdl else { return nil }
        return sideToMove == .white ? WinDrawLoss(win: w, draw: d, loss: l) : WinDrawLoss(win: l, draw: d, loss: w)
    }
}

public enum UCIMessage: Sendable, Equatable {
    case uciOK
    case readyOK
    case id(name: String)
    case info(UCIInfo)
    case bestMove(String, ponder: String?)
    case option(String)
    case other(String)
}

public enum UCIParser {
    public static func parse(_ line: String) -> UCIMessage {
        let tokens = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let head = tokens.first else { return .other(line) }
        switch head {
        case "uciok": return .uciOK
        case "readyok": return .readyOK
        case "id":
            if tokens.count >= 3, tokens[1] == "name" {
                return .id(name: tokens[2...].joined(separator: " "))
            }
            return .other(line)
        case "bestmove":
            guard tokens.count >= 2 else { return .other(line) }
            let ponder = tokens.count >= 4 && tokens[2] == "ponder" ? tokens[3] : nil
            return .bestMove(tokens[1], ponder: ponder)
        case "option": return .option(line)
        case "info": return .info(parseInfo(tokens))
        default: return .other(line)
        }
    }

    static func parseInfo(_ tokens: [String]) -> UCIInfo {
        var info = UCIInfo()
        var i = 1
        func int(_ at: Int) -> Int? { at < tokens.count ? Int(tokens[at]) : nil }
        while i < tokens.count {
            switch tokens[i] {
            case "depth": info.depth = int(i + 1); i += 2
            case "seldepth": info.selectiveDepth = int(i + 1); i += 2
            case "multipv": info.multipv = int(i + 1) ?? 1; i += 2
            case "nodes": info.nodes = int(i + 1); i += 2
            case "nps": info.nodesPerSecond = int(i + 1); i += 2
            case "time": info.timeMilliseconds = int(i + 1); i += 2
            case "tbhits": info.tablebaseHits = int(i + 1); i += 2
            case "hashfull": i += 2
            case "currmove": info.currentMove = i + 1 < tokens.count ? tokens[i + 1] : nil; i += 2
            case "currmovenumber": i += 2
            case "score":
                i += 1
                while i < tokens.count {
                    switch tokens[i] {
                    case "cp": info.centipawns = int(i + 1); i += 2
                    case "mate": info.mate = int(i + 1); i += 2
                    case "lowerbound": info.lowerBound = true; i += 1
                    case "upperbound": info.upperBound = true; i += 1
                    default: break
                    }
                    if i < tokens.count, !["cp", "mate", "lowerbound", "upperbound"].contains(tokens[i]) { break }
                }
            case "wdl":
                if let w = int(i + 1), let d = int(i + 2), let l = int(i + 3) { info.wdl = (w, d, l) }
                i += 4
            case "pv":
                info.pv = Array(tokens[(i + 1)...])
                i = tokens.count
            case "string":
                info.string = tokens[(i + 1)...].joined(separator: " ")
                i = tokens.count
            default:
                i += 1
            }
        }
        return info
    }
}
