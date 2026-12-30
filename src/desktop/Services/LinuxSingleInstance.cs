using System.Net.Sockets;
using System.Text;

namespace HanVGamepad.Desktop.Services
{
    /// <summary>
    /// Linux 单实例：Unix Domain Socket 既承担互斥，也承担“唤起已有窗口”的 IPC。
    /// 连接失败通常意味着上次进程异常退出留下了死 socket，此时清理后接管监听。
    /// </summary>
    public sealed class LinuxSingleInstance : IDisposable
    {
        private const string ShowCommand = "SHOW";
        private const string SocketFileName = "hanvgamepad-desktop.sock";

        private readonly string _socketPath;
        private readonly object _sync = new();

        private Socket? _listener;
        private CancellationTokenSource? _cancellation;
        private Action? _showRequested;
        private bool _showPending;
        private bool _ownsSocketFile;
        private bool _disposed;

        public static LinuxSingleInstance? Current { get; private set; }

        public LinuxSingleInstance()
        {
            string? runtimeDir = Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR");
            string baseDir = string.IsNullOrWhiteSpace(runtimeDir) ? Path.GetTempPath() : runtimeDir;
            _socketPath = Path.Combine(baseDir, SocketFileName);
        }

        public event Action? ShowRequested
        {
            add
            {
                if (value is null)
                {
                    return;
                }

                bool invokeNow;
                lock (_sync)
                {
                    _showRequested += value;
                    invokeNow = _showPending;
                    _showPending = false;
                }

                if (invokeNow)
                {
                    value();
                }
            }
            remove
            {
                lock (_sync)
                {
                    _showRequested -= value;
                }
            }
        }

        /// <summary>
        /// 尝试成为主实例。已有实例在监听时发送 SHOW 并返回 false；
        /// 成功绑定监听后返回 true。
        /// </summary>
        public bool Start()
        {
            if (!OperatingSystem.IsLinux())
            {
                throw new PlatformNotSupportedException("LinuxSingleInstance 仅支持 Linux。");
            }

            if (TrySendShow())
            {
                return false;
            }

            TryDeleteSocketFile();

            var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            try
            {
                listener.Bind(new UnixDomainSocketEndPoint(_socketPath));
                listener.Listen(4);
            }
            catch (SocketException)
            {
                listener.Dispose();

                // 清理与绑定之间可能有另一个实例抢先接管，再试一次唤起。
                if (TrySendShow())
                {
                    return false;
                }

                throw;
            }

            _listener = listener;
            _cancellation = new CancellationTokenSource();
            _ownsSocketFile = true;
            Current = this;
            _ = AcceptLoopAsync(_cancellation.Token);
            return true;
        }

        private bool TrySendShow()
        {
            try
            {
                using var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
                socket.SendTimeout = 500;
                socket.Connect(new UnixDomainSocketEndPoint(_socketPath));
                socket.Send(Encoding.UTF8.GetBytes(ShowCommand + "\n"));
                return true;
            }
            catch (SocketException)
            {
                return false;
            }
            catch (IOException)
            {
                return false;
            }
        }

        private void TryDeleteSocketFile()
        {
            try
            {
                File.Delete(_socketPath);
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }

        private async Task AcceptLoopAsync(CancellationToken cancellationToken)
        {
            Socket? listener = _listener;
            while (!cancellationToken.IsCancellationRequested && listener is not null)
            {
                Socket connection;
                try
                {
                    connection = await listener.AcceptAsync(cancellationToken);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
                catch (ObjectDisposedException)
                {
                    break;
                }
                catch (SocketException)
                {
                    if (cancellationToken.IsCancellationRequested)
                    {
                        break;
                    }

                    continue;
                }

                _ = HandleConnectionAsync(connection, cancellationToken);
            }
        }

        private async Task HandleConnectionAsync(Socket connection, CancellationToken cancellationToken)
        {
            using (connection)
            {
                try
                {
                    using var stream = new NetworkStream(connection, ownsSocket: false);
                    byte[] buffer = new byte[64];
                    int read = await stream.ReadAsync(buffer, cancellationToken);
                    if (read <= 0)
                    {
                        return;
                    }

                    string command = Encoding.UTF8.GetString(buffer, 0, read).Trim();
                    if (command.Equals(ShowCommand, StringComparison.Ordinal))
                    {
                        RequestShow();
                    }
                }
                catch (OperationCanceledException)
                {
                }
                catch (IOException)
                {
                }
                catch (SocketException)
                {
                }
            }
        }

        private void RequestShow()
        {
            Action? handler;
            lock (_sync)
            {
                handler = _showRequested;
                if (handler is null)
                {
                    _showPending = true;
                    return;
                }
            }

            handler();
        }

        public void Dispose()
        {
            lock (_sync)
            {
                if (_disposed)
                {
                    return;
                }

                _disposed = true;
                _showRequested = null;
                _showPending = false;
            }

            _cancellation?.Cancel();
            _cancellation?.Dispose();
            _cancellation = null;

            _listener?.Dispose();
            _listener = null;

            if (ReferenceEquals(Current, this))
            {
                Current = null;
            }

            if (_ownsSocketFile)
            {
                TryDeleteSocketFile();
            }
        }
    }
}
