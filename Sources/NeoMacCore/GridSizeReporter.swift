/// Decides when a window tells its server how many columns and rows fit
/// (SPEC.md WIN-4, FONT-6, PROC-4).
///
/// A server can be told only once `nvim_ui_attach` has been sent: before that it has no UI
/// to resize and refuses the request. So a change of size on a connection that has not
/// attached yet is neither sent nor kept; the attach itself carries the size as it is when
/// it is sent, and what fits when it returns is compared with what the server was told.
public struct GridSizeReporter: Sendable, Equatable {
  public struct Size: Sendable, Equatable {
    public var columns: Int
    public var rows: Int

    public init(columns: Int, rows: Int) {
      self.columns = columns
      self.rows = rows
    }
  }

  /// The size `nvim_ui_attach` was called with; nil until it is sent.
  private var attachSize: Size?
  /// The size the server was last told, by the attach or by a resize request.
  private var reported: Size?

  public init() {}

  /// A new connection: nothing has been sent on it, and nothing is carried over from the
  /// connection before (SPEC.md PROC-1).
  public mutating func connected() {
    self = GridSizeReporter()
  }

  /// `nvim_ui_attach` is about to be sent with `size`.
  public mutating func willAttach(with size: Size) {
    attachSize = size
    reported = size
  }

  /// What fits is now `size`.
  /// - Returns: the size to request with `nvim_ui_try_resize`, or nil when nothing is to be
  ///   sent: the server has been told this size already, or cannot be told anything yet.
  public mutating func fits(_ size: Size) -> Size? {
    guard attachSize != nil, size != reported else { return nil }
    reported = size
    return size
  }

  /// `nvim_ui_attach` has returned, and what fits is `size`.
  ///
  /// A request made while the attach was on its way may have reached the server before the
  /// attach did, and been refused; or after it, and been carried out. Which is not known,
  /// so after such a request the size is requested once more, whatever it is. Requests are
  /// written to the connection in the order they are made, so among themselves the last
  /// one is the one that stands; only the attach, written from elsewhere, can fall between
  /// them. If the last request named the size the attach asked for, the server has that
  /// size either way and nothing more is needed.
  /// - Returns: the size to request with `nvim_ui_try_resize`, or nil.
  public mutating func didAttach(fitting size: Size) -> Size? {
    if reported != attachSize { reported = nil }
    return fits(size)
  }
}
