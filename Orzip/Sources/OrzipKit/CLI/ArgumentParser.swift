import Foundation

public struct ListCommandOptions {
    public var archive: String
    public var password: String?
    public var sevenZip: String?
}

public struct ExtractCommandOptions {
    public var archive: String
    public var output: String
    public var conflict: ConflictPolicy
    public var stripAuxiliary: Bool
    public var password: String?
    public var sevenZip: String?
}

public struct CreateCommandOptions {
    public var output: String
    public var inputs: [String]
    public var level: Int?
    public var password: String?
    public var splitMegabytes: Int?
}

public struct SearchCommandOptions {
    public var archive: String
    public var query: String
    public var password: String?
    public var sevenZip: String?
}

public enum ParsedCommand {
    case list(ListCommandOptions)
    case extract(ExtractCommandOptions)
    case create(CreateCommandOptions)
    case search(SearchCommandOptions)
}

public struct CLIInvocation {
    public var verbose: Bool
    public var command: ParsedCommand

    public var sevenZipOverride: String? {
        switch command {
        case .list(let options): return options.sevenZip
        case .extract(let options): return options.sevenZip
        case .create: return nil
        case .search(let options): return options.sevenZip
        }
    }
}

public enum CLIParseOutcome {
    case help
    case version
    case run(CLIInvocation)
}

public enum HelpText {
    public static let usage = """
    usage: orzip <command> [options]

    Commands:
      list     List archive entries as TSV: <path>\\t<size>\\t<mtime>
      extract  Safely extract an archive into a directory
      create   Create a .zip or .tar.gz archive
      search   Search entry basenames inside an archive

    Global options (before the command):
          --verbose  Print external tool invocations to stderr (passwords masked)

    Top-level options:
      -h, --help     Show this help and exit
          --version  Show the version and exit

    list:     orzip list <archive> [--password <pw>] [--7zz <path>]
    extract:  orzip extract <archive> -o <dir> [--conflict overwrite|skip|rename]
                                      [--strip-aux] [--password <pw>] [--7zz <path>]
    create:   orzip create <output> <inputs...> [--level 0-9] [--password <pw>]
                                      [--split <MB>]
    search:   orzip search <archive> <query> [--password <pw>] [--7zz <path>]

    Environment:
      ORZIP_7ZZ  Path to the 7zz executable (7z/rar/xz support; --7zz wins)

    Exit codes:
      0 OK, 1 internal, 2 usage, 3 unsupported format, 4 corrupt archive,
      5 password, 6 unsafe path, 7 I/O, 8 missing external tool, 9 partial
    """
}

/// Hand-written argument parser (no third-party dependencies, NFR-09).
public enum ArgumentParser {
    public static func parse(arguments: [String]) throws -> CLIParseOutcome {
        var tokens = Array(arguments.dropFirst())
        if tokens.isEmpty {
            throw OrzipError(.usage, subject: "usage", message: "missing command; run 'orzip --help'")
        }
        var verbose = false
        while let first = tokens.first, first == "--verbose" {
            verbose = true
            tokens.removeFirst()
        }
        if tokens.contains("--help") || tokens.contains("-h") {
            return .help
        }
        guard let commandToken = tokens.first else {
            throw OrzipError(.usage, subject: "usage", message: "missing command; run 'orzip --help'")
        }
        tokens.removeFirst()

        switch commandToken {
        case "--help", "-h":
            return .help
        case "--version":
            guard tokens.isEmpty else {
                throw OrzipError(.usage, subject: "usage", message: "--version does not take arguments")
            }
            return .version
        case "list":
            return .run(CLIInvocation(verbose: verbose, command: .list(try parseList(tokens))))
        case "extract":
            return .run(CLIInvocation(verbose: verbose, command: .extract(try parseExtract(tokens))))
        case "create":
            return .run(CLIInvocation(verbose: verbose, command: .create(try parseCreate(tokens))))
        case "search":
            return .run(CLIInvocation(verbose: verbose, command: .search(try parseSearch(tokens))))
        default:
            if commandToken.hasPrefix("-") {
                throw OrzipError(.usage, subject: "usage", message: "unknown option '\(commandToken)'")
            }
            throw OrzipError(.usage, subject: "usage", message: "unknown command '\(commandToken)'")
        }
    }

    // MARK: - Per-command parsers

    private static func parseList(_ tokens: [String]) throws -> ListCommandOptions {
        var archive: String?
        var password: String?
        var sevenZip: String?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case "--password":
                password = try value(for: token, tokens: tokens, index: &index)
            case "--7zz":
                sevenZip = try value(for: token, tokens: tokens, index: &index)
            default:
                if let inline = inlineValue(token, name: "--password") {
                    password = inline
                    index += 1
                } else if let inline = inlineValue(token, name: "--7zz") {
                    sevenZip = inline
                    index += 1
                } else if token.hasPrefix("-") {
                    throw OrzipError(.usage, subject: "usage", message: "unknown option '\(token)' for 'list'")
                } else {
                    guard archive == nil else {
                        throw OrzipError(.usage, subject: "usage", message: "unexpected argument '\(token)' for 'list'")
                    }
                    archive = token
                    index += 1
                }
            }
        }
        guard let archive else {
            throw OrzipError(.usage, subject: "usage", message: "missing required argument <archive> for 'list'")
        }
        return ListCommandOptions(archive: archive, password: password, sevenZip: sevenZip)
    }

    private static func parseExtract(_ tokens: [String]) throws -> ExtractCommandOptions {
        var archive: String?
        var output: String?
        var conflict: ConflictPolicy = .rename
        var stripAuxiliary = false
        var password: String?
        var sevenZip: String?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case "--password":
                password = try value(for: token, tokens: tokens, index: &index)
            case "--7zz":
                sevenZip = try value(for: token, tokens: tokens, index: &index)
            case "-o", "--output":
                output = try value(for: token, tokens: tokens, index: &index)
            case "--conflict":
                let raw = try value(for: token, tokens: tokens, index: &index)
                guard let policy = ConflictPolicy(rawValue: raw) else {
                    throw OrzipError(.usage, subject: "usage",
                                     message: "--conflict must be one of: overwrite, skip, rename (got '\(raw)')")
                }
                conflict = policy
            case "--strip-aux":
                stripAuxiliary = true
                index += 1
            default:
                if let inline = inlineValue(token, name: "--password") {
                    password = inline
                    index += 1
                } else if let inline = inlineValue(token, name: "--7zz") {
                    sevenZip = inline
                    index += 1
                } else if let inline = inlineValue(token, name: "--conflict") {
                    guard let policy = ConflictPolicy(rawValue: inline) else {
                        throw OrzipError(.usage, subject: "usage",
                                         message: "--conflict must be one of: overwrite, skip, rename (got '\(inline)')")
                    }
                    conflict = policy
                    index += 1
                } else if token.hasPrefix("-"), token != "-" {
                    throw OrzipError(.usage, subject: "usage", message: "unknown option '\(token)' for 'extract'")
                } else {
                    guard archive == nil else {
                        throw OrzipError(.usage, subject: "usage", message: "unexpected argument '\(token)' for 'extract'")
                    }
                    archive = token
                    index += 1
                }
            }
        }
        guard let archive else {
            throw OrzipError(.usage, subject: "usage", message: "missing required argument <archive> for 'extract'")
        }
        guard let output else {
            throw OrzipError(.usage, subject: "usage", message: "missing required option -o <dir> for 'extract'")
        }
        return ExtractCommandOptions(archive: archive,
                                     output: output,
                                     conflict: conflict,
                                     stripAuxiliary: stripAuxiliary,
                                     password: password,
                                     sevenZip: sevenZip)
    }

    private static func parseCreate(_ tokens: [String]) throws -> CreateCommandOptions {
        var positionals: [String] = []
        var level: Int?
        var password: String?
        var splitMegabytes: Int?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case "--password":
                password = try value(for: token, tokens: tokens, index: &index)
            case "--level":
                let raw = try value(for: token, tokens: tokens, index: &index)
                guard let parsed = Int(raw) else {
                    throw OrzipError(.usage, subject: "usage", message: "--level requires an integer between 0 and 9 (got '\(raw)')")
                }
                level = parsed
            case "--split":
                let raw = try value(for: token, tokens: tokens, index: &index)
                guard let parsed = Int(raw) else {
                    throw OrzipError(.usage, subject: "usage", message: "--split requires an integer number of megabytes (got '\(raw)')")
                }
                splitMegabytes = parsed
            default:
                if let inline = inlineValue(token, name: "--password") {
                    password = inline
                    index += 1
                } else if let inline = inlineValue(token, name: "--level") {
                    guard let parsed = Int(inline) else {
                        throw OrzipError(.usage, subject: "usage", message: "--level requires an integer between 0 and 9 (got '\(inline)')")
                    }
                    level = parsed
                    index += 1
                } else if let inline = inlineValue(token, name: "--split") {
                    guard let parsed = Int(inline) else {
                        throw OrzipError(.usage, subject: "usage", message: "--split requires an integer number of megabytes (got '\(inline)')")
                    }
                    splitMegabytes = parsed
                    index += 1
                } else if token.hasPrefix("-"), token != "-" {
                    throw OrzipError(.usage, subject: "usage", message: "unknown option '\(token)' for 'create'")
                } else {
                    positionals.append(token)
                    index += 1
                }
            }
        }
        guard let output = positionals.first else {
            throw OrzipError(.usage, subject: "usage", message: "missing required argument <output> for 'create'")
        }
        let inputs = Array(positionals.dropFirst())
        guard !inputs.isEmpty else {
            throw OrzipError(.usage, subject: "usage", message: "missing required argument <inputs...> for 'create'")
        }
        return CreateCommandOptions(output: output,
                                    inputs: inputs,
                                    level: level,
                                    password: password,
                                    splitMegabytes: splitMegabytes)
    }

    private static func parseSearch(_ tokens: [String]) throws -> SearchCommandOptions {
        var positionals: [String] = []
        var password: String?
        var sevenZip: String?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case "--password":
                password = try value(for: token, tokens: tokens, index: &index)
            case "--7zz":
                sevenZip = try value(for: token, tokens: tokens, index: &index)
            default:
                if let inline = inlineValue(token, name: "--password") {
                    password = inline
                    index += 1
                } else if let inline = inlineValue(token, name: "--7zz") {
                    sevenZip = inline
                    index += 1
                } else if token.hasPrefix("-"), token != "-" {
                    throw OrzipError(.usage, subject: "usage", message: "unknown option '\(token)' for 'search'")
                } else {
                    positionals.append(token)
                    index += 1
                }
            }
        }
        guard positionals.count >= 1 else {
            throw OrzipError(.usage, subject: "usage", message: "missing required argument <archive> for 'search'")
        }
        guard positionals.count >= 2 else {
            throw OrzipError(.usage, subject: "usage", message: "missing required argument <query> for 'search'")
        }
        guard positionals.count == 2 else {
            throw OrzipError(.usage, subject: "usage", message: "unexpected argument '\(positionals[2])' for 'search'")
        }
        return SearchCommandOptions(archive: positionals[0], query: positionals[1], password: password, sevenZip: sevenZip)
    }

    // MARK: - Helpers

    private static func value(for option: String, tokens: [String], index: inout Int) throws -> String {
        guard index + 1 < tokens.count else {
            throw OrzipError(.usage, subject: "usage", message: "option \(option) requires a value")
        }
        let value = tokens[index + 1]
        index += 2
        return value
    }

    private static func inlineValue(_ token: String, name: String) -> String? {
        let prefix = name + "="
        guard token.hasPrefix(prefix) else { return nil }
        return String(token.dropFirst(prefix.count))
    }
}
