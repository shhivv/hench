import Foundation
import HostServer

// thirdhand-host: the action host from a terminal. Subcommands arrive with the MCP server.
FileHandle.standardError.write(Data("thirdhand-host: not yet wired\n".utf8))
exit(64)
