import CLIProtocol
import Foundation

// The neomac command-line tool (SPEC.md section 14.3). Implemented in Phase 10.
// Until then it reports that it is unavailable, using the exit status the spec
// reserves for "the app could not be reached" (69).
FileHandle.standardError.write(Data("neomac: not implemented yet\n".utf8))
exit(69)
