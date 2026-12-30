using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace HanVGamepad.Desktop.Services
{
    /// <summary>
    /// 一个本机 IPv4 地址及其网卡类型。Kind 是稳定键（"wifi" / "ethernet" / "other"），
    /// 显示文案由界面按语言自己映射（Strings.IpLabel），这里不塞任何语言字面量。
    /// </summary>
    public sealed record LocalAddress(string Ip, string Kind, string Label);

    public static class NetworkHelper
    {
        private static readonly string[] LinuxVirtualInterfacePrefixes =
        {
            "docker", "podman", "br-", "veth", "virbr", "vmnet",
            "vboxnet", "cni", "flannel", "kube"
        };

        /// <summary>获取所有本机 IPv4 地址，按默认网关与网卡类型排序，附带网卡类型。</summary>
        public static List<LocalAddress> GetAllLocalIPv4Addresses()
        {
            List<LocalAddress> addresses = new List<LocalAddress>();

            var upInterfaces = NetworkInterface.GetAllNetworkInterfaces()
                .Where(item => item.OperationalStatus == OperationalStatus.Up);

            IEnumerable<NetworkInterface> sortedInterfaces = OperatingSystem.IsLinux()
                ? upInterfaces
                    .Where(item => !IsLinuxVirtualInterface(item.Name))
                    .OrderBy(GetLinuxInterfacePriority)
                : upInterfaces.OrderByDescending(item =>
                    item.Description.Contains("Wireless", StringComparison.OrdinalIgnoreCase) ||
                    item.Description.Contains("Wi-Fi", StringComparison.OrdinalIgnoreCase) ||
                    item.Name.Contains("Wi-Fi", StringComparison.OrdinalIgnoreCase) ||
                    item.Description.Contains("802.11", StringComparison.OrdinalIgnoreCase)
                );

            foreach (NetworkInterface item in sortedInterfaces)
            {
                (string kind, string label) = MapInterfaceKind(item);
                IPInterfaceProperties adapterProperties = item.GetIPProperties();

                foreach (UnicastIPAddressInformation ip in adapterProperties.UnicastAddresses)
                {
                    // 只要真实 IPv4，忽略回环。
                    if (ip.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ip.Address))
                    {
                        string ipAddress = ip.Address.ToString();

                        if (!addresses.Any(existing => existing.Ip == ipAddress))
                        {
                            addresses.Add(new LocalAddress(ipAddress, kind, label));
                        }
                    }
                }
            }

            return addresses;
        }

        private static int GetLinuxInterfacePriority(NetworkInterface item)
        {
            IPInterfaceProperties properties = item.GetIPProperties();
            bool hasIpv4Gateway = properties.GatewayAddresses.Any(gateway =>
                gateway.Address.AddressFamily == AddressFamily.InterNetwork);

            int typePriority = IsLinuxWifi(item) ? 0
                : IsLinuxEthernet(item) ? 1
                : IsLinuxTunnel(item) ? 3
                : 2;

            return hasIpv4Gateway ? typePriority : typePriority + 10;
        }

        private static bool IsLinuxVirtualInterface(string name)
        {
            if (name.Equals("lo", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }

            return LinuxVirtualInterfacePrefixes.Any(prefix =>
                name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase));
        }

        private static bool IsLinuxWifi(NetworkInterface item)
        {
            if (item.NetworkInterfaceType == NetworkInterfaceType.Wireless80211)
            {
                return true;
            }

            if (Directory.Exists(Path.Combine("/sys/class/net", item.Name, "wireless")))
            {
                return true;
            }

            return item.Name.StartsWith("wl", StringComparison.OrdinalIgnoreCase);
        }

        private static bool IsLinuxEthernet(NetworkInterface item)
        {
            return item.NetworkInterfaceType == NetworkInterfaceType.Ethernet ||
                item.Name.StartsWith("en", StringComparison.OrdinalIgnoreCase) ||
                item.Name.StartsWith("eth", StringComparison.OrdinalIgnoreCase);
        }

        private static bool IsLinuxTunnel(NetworkInterface item)
        {
            return item.Name.StartsWith("tun", StringComparison.OrdinalIgnoreCase) ||
                item.Name.StartsWith("tap", StringComparison.OrdinalIgnoreCase) ||
                item.Name.StartsWith("wg", StringComparison.OrdinalIgnoreCase) ||
                item.Name.StartsWith("tailscale", StringComparison.OrdinalIgnoreCase);
        }

        private static (string kind, string label) MapInterfaceKind(NetworkInterface item)
        {
            if (OperatingSystem.IsLinux() && IsLinuxWifi(item))
            {
                return ("wifi", "Wi-Fi");
            }

            return item.NetworkInterfaceType switch
            {
                NetworkInterfaceType.Wireless80211 => ("wifi", "Wi-Fi"),
                NetworkInterfaceType.Ethernet => ("ethernet", "以太网"),
                _ => ("other", "其它")
            };
        }
    }
}
