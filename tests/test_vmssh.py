"""Unit tests for the parts of vmssh that need no VM: keymap, XML edits,
port picking, host entries. Run: python3 -m unittest discover -s tests"""
import importlib.machinery
import importlib.util
import os
import tempfile
import unittest
from pathlib import Path

_tmp = tempfile.mkdtemp(prefix="vmssh-test-")
os.environ["VMSSH_SSH_DIR"] = os.path.join(_tmp, "ssh")
os.environ["VMSSH_STATE_DIR"] = os.path.join(_tmp, "state")

_path = str(Path(__file__).resolve().parent.parent / "bin" / "vmssh")
_loader = importlib.machinery.SourceFileLoader("vmssh", _path)
_spec = importlib.util.spec_from_loader("vmssh", _loader)
vmssh = importlib.util.module_from_spec(_spec)
_loader.exec_module(vmssh)

PASST_XML = """<domain type='kvm'>
  <name>t</name>
  <metadata>
    <libosinfo:libosinfo xmlns:libosinfo="http://libosinfo.org/xmlns/libvirt/domain/1.0">
      <libosinfo:os id="http://archlinux.org/archlinux/rolling"/>
    </libosinfo:libosinfo>
  </metadata>
  <devices>
    <disk type='file' device='disk'><source file='/vms/t.qcow2'/><target dev='vda' bus='virtio'/></disk>
    <disk type='file' device='cdrom'><target dev='sda' bus='sata'/></disk>
    <interface type='user'>
      <mac address='52:54:00:00:00:01'/>
      <model type='virtio'/>
      <backend type='passt'/>
    </interface>
  </devices>
</domain>"""

SLIRP_XML = PASST_XML.replace("<backend type='passt'/>", "")
BRIDGE_XML = """<domain><name>b</name><devices>
  <interface type='bridge'><source bridge='br-lab'/><model type='e1000'/></interface>
</devices></domain>"""


class Keymap(unittest.TestCase):
    def test_lower_upper_symbols(self):
        self.assertEqual(vmssh.keystrokes("a"), [["KEY_A"]])
        self.assertEqual(vmssh.keystrokes("A"), [["KEY_LEFTSHIFT", "KEY_A"]])
        self.assertEqual(vmssh.keystrokes("+/="),
                         [["KEY_LEFTSHIFT", "KEY_EQUAL"], ["KEY_SLASH"], ["KEY_EQUAL"]])
        self.assertEqual(vmssh.keystrokes("~\n"),
                         [["KEY_LEFTSHIFT", "KEY_GRAVE"], ["KEY_ENTER"]])

    def test_every_printable_ascii_is_typeable(self):
        for c in map(chr, range(32, 127)):
            vmssh.keystrokes(c)

    def test_rejects_non_ascii_and_controls(self):
        for bad in ("é", "\x1b", "\r", "\x00"):
            with self.assertRaises(vmssh.VmsshError):
                vmssh.keystrokes(bad)

    def test_type_line_is_typeable(self):
        pub = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK+/9zZ= vmssh-t"
        for sshd in (False, True):
            line = vmssh.type_line(pub, sshd)
            vmssh.keystrokes(line)
            self.assertTrue(line.endswith("\n"))
            self.assertIn(f"'{pub}'", line)


class Vsock(unittest.TestCase):
    PUB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK+/9zZ= vmssh-t"

    def test_units(self):
        u = vmssh.vsock_units(2200)
        self.assertIn("ListenStream=vsock::2200", u["vmssh-vsock.socket"])
        self.assertIn("Accept=yes", u["vmssh-vsock.socket"])
        self.assertIn("ExecStart=-/usr/sbin/sshd -i", u["vmssh-vsock@.service"])

    def test_type_line_vsock(self):
        line = vmssh.type_line(self.PUB, False, 22, vsock=True)
        vmssh.keystrokes(line)
        self.assertEqual(line.count("sudo -v"), 1)
        self.assertLess(line.index("sudo -v"), line.index("sudo tee"))
        self.assertNotIn("ufw", line)
        self.assertNotIn("enable --now", line)
        # --enable-sshd is ignored with vsock: never open the network port
        self.assertNotIn("ufw", vmssh.type_line(self.PUB, True, 22, vsock=True))

    def test_root_script_has_no_sudo(self):
        self.assertNotIn("sudo", vmssh.vsock_units_sh(22))


class PubKey(unittest.TestCase):
    KEY = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK+/9zZ="

    def test_keeps_safe_comment(self):
        self.assertEqual(vmssh.safe_pubkey_line(self.KEY + " me@host\n"), self.KEY + " me@host")

    def test_replaces_hostile_comment(self):
        for bad in ("x'; rm -rf ~; echo '", "a b", "$(id)", "`id`", "a\\b"):
            self.assertEqual(vmssh.safe_pubkey_line(f"{self.KEY} {bad}"), self.KEY + " vmssh")
            self.assertNotIn(bad, vmssh.type_line(f"{self.KEY} {bad}", True))

    def test_rejects_non_keys(self):
        for bad in ("", "hello", "ssh-ed25519", "ssh-ed25519 AAA'A", "ssh-dss AAAA",
                    self.KEY + "\n" + self.KEY, "-----BEGIN OPENSSH PRIVATE KEY-----"):
            with self.assertRaises(vmssh.VmsshError):
                vmssh.safe_pubkey_line(bad)

    def test_type_line_validates_too(self):
        with self.assertRaises(vmssh.VmsshError):
            vmssh.type_line("ssh-ed25519 AAAA' ; id ; '", False)


class Xml(unittest.TestCase):
    def test_add_forward_on_passt(self):
        new, ch = vmssh.add_forward(PASST_XML, 2223)
        self.assertEqual(ch, {"forward": 2223, "passt_added": False})
        root = vmssh.parse_xml(new)
        self.assertEqual(vmssh.forwards(root), [(2223, 22, "127.0.0.1")])
        self.assertEqual(vmssh.ssh_forward(root), (2223, "127.0.0.1"))

    def test_namespace_prefix_survives(self):
        new, _ = vmssh.add_forward(PASST_XML, 2223)
        self.assertIn("libosinfo:os", new)
        self.assertNotIn("ns0:", new)

    def test_slirp_needs_flag(self):
        with self.assertRaises(vmssh.VmsshError):
            vmssh.add_forward(SLIRP_XML, 2223)
        new, ch = vmssh.add_forward(SLIRP_XML, 2223, allow_add_passt=True)
        self.assertTrue(ch["passt_added"])
        self.assertTrue(vmssh.has_passt(vmssh.user_ifaces(vmssh.parse_xml(new))[0]))

    def test_bridge_only_errors(self):
        with self.assertRaises(vmssh.VmsshError):
            vmssh.add_forward(BRIDGE_XML, 2223)

    def test_remove_forward_round_trip(self):
        new, _ = vmssh.add_forward(SLIRP_XML, 2223, allow_add_passt=True)
        back = vmssh.parse_xml(vmssh.remove_forward(new, 2223, remove_passt=True))
        self.assertEqual(vmssh.forwards(back), [])
        self.assertFalse(vmssh.has_passt(vmssh.user_ifaces(back)[0]))

    def test_remove_forward_keeps_other_forwards(self):
        new, _ = vmssh.add_forward(PASST_XML, 2223)
        new, _ = vmssh.add_forward(new, 8080, guest_port=80)
        back = vmssh.parse_xml(vmssh.remove_forward(new, 2223, remove_passt=True))
        self.assertEqual(vmssh.forwards(back), [(8080, 80, "127.0.0.1")])
        self.assertTrue(vmssh.has_passt(vmssh.user_ifaces(back)[0]))

    def test_remove_passt_only_on_our_nic(self):
        # NIC 1 was SLIRP and switched by --passt; NIC 2 was passt already.
        new, ch = vmssh.add_forward(SLIRP_XML, 2223, allow_add_passt=True)
        self.assertIsNone(ch["passt_prev_backend"])
        merged = new.replace("</devices>", """<interface type='user'>
      <mac address='52:54:00:00:00:02'/><backend type='passt' logFile='/x.log'/>
    </interface></devices>""")
        back = vmssh.parse_xml(vmssh.remove_forward(merged, 2223, remove_passt=True))
        a, b = vmssh.user_ifaces(back)
        self.assertFalse(vmssh.has_passt(a))
        self.assertTrue(vmssh.has_passt(b))
        self.assertEqual(b.find("backend").get("logFile"), "/x.log")

    def test_remove_passt_restores_old_backend(self):
        old = SLIRP_XML.replace("<model type='virtio'/>",
                                "<model type='virtio'/><backend tap='/dev/x'/>")
        new, ch = vmssh.add_forward(old, 2223, allow_add_passt=True)
        self.assertEqual(ch["passt_prev_backend"], {"tap": "/dev/x"})
        back = vmssh.parse_xml(vmssh.remove_forward(new, 2223, True, ch["passt_prev_backend"]))
        self.assertEqual(vmssh.user_ifaces(back)[0].find("backend").attrib, {"tap": "/dev/x"})

    def test_ssh_forward_address(self):
        new, _ = vmssh.add_forward(PASST_XML, 2223)
        self.assertEqual(vmssh.ssh_forward(vmssh.parse_xml(new)), (2223, "127.0.0.1"))
        lan = new.replace("address=\"127.0.0.1\"", "address=\"192.168.1.5\"")
        self.assertEqual(vmssh.ssh_forward(vmssh.parse_xml(lan)), (2223, "192.168.1.5"))
        wild = new.replace("address=\"127.0.0.1\"", "address=\"0.0.0.0\"")
        self.assertEqual(vmssh.ssh_forward(vmssh.parse_xml(wild)), (2223, "127.0.0.1"))
        v6 = new.replace("address=\"127.0.0.1\"", "address=\"::\"")
        self.assertEqual(vmssh.ssh_forward(vmssh.parse_xml(v6)), (2223, "::1"))

    def test_remove_passt_restores_bare_backend(self):
        bare = SLIRP_XML.replace("<model type='virtio'/>", "<model type='virtio'/><backend/>")
        new, ch = vmssh.add_forward(bare, 2223, allow_add_passt=True)
        self.assertEqual(ch["passt_prev_backend"], {})
        back = vmssh.parse_xml(vmssh.remove_forward(new, 2223, True, {}))
        b = vmssh.user_ifaces(back)[0].find("backend")
        self.assertIsNotNone(b)
        self.assertEqual(b.attrib, {})

    def test_agent_channel(self):
        new, added = vmssh.add_agent_channel(PASST_XML)
        self.assertTrue(added)
        self.assertTrue(vmssh.has_agent_channel(vmssh.parse_xml(new)))
        self.assertEqual(vmssh.add_agent_channel(new), (new, False))
        self.assertFalse(vmssh.has_agent_channel(
            vmssh.parse_xml(vmssh.remove_agent_channel(new))))

    def test_vsock_round_trip(self):
        new, added = vmssh.add_vsock(PASST_XML)
        self.assertTrue(added)
        root = vmssh.parse_xml(new)
        self.assertTrue(vmssh.has_vsock(root))
        self.assertEqual(root.find("./devices/vsock/cid").get("auto"), "yes")
        self.assertEqual(vmssh.add_vsock(new), (new, False))
        self.assertFalse(vmssh.has_vsock(vmssh.parse_xml(vmssh.remove_vsock(new))))

    def test_disks_and_backingstore(self):
        root = vmssh.parse_xml(PASST_XML)
        self.assertEqual(vmssh.disk_sources(root), ["/vms/t.qcow2"])
        self.assertFalse(vmssh.has_empty_backingstore(root))
        bad = PASST_XML.replace("<target dev='vda'", "<backingStore/><target dev='vda'")
        self.assertTrue(vmssh.has_empty_backingstore(vmssh.parse_xml(bad)))


class Misc(unittest.TestCase):
    def test_pick_port_skips_used_and_busy(self):
        self.assertEqual(vmssh.pick_port({2222, 2223}, is_free=lambda p: p != 2224), 2225)

    def test_host_conf(self):
        conf = vmssh.render_host_conf("oldbox", "10.0.0.5", 22, "admin", "/k/oldbox", legacy=True)
        self.assertIn("Host vm-oldbox\n", conf)
        self.assertIn("IdentitiesOnly yes", conf)
        self.assertIn("oldbox.known_hosts", conf)
        self.assertIn("PubkeyAcceptedAlgorithms +ssh-rsa", conf)
        self.assertNotIn("ssh-rsa", vmssh.render_host_conf("t", "127.0.0.1", 2222, "alice", "/k/t"))

    def test_vsock_host_conf(self):
        conf = vmssh.render_host_conf("t", vmssh.proxy_hostname("t", "qemu:///session"), 22,
                                      "alice", "/k/t", proxy="/usr/lib/libvirt/libvirt-ssh-proxy")
        self.assertIn("HostName qemu:session/t\n", conf)
        self.assertIn("ProxyCommand /usr/lib/libvirt/libvirt-ssh-proxy %h %p", conf)
        self.assertIn("ProxyUseFdpass yes", conf)
        self.assertEqual(vmssh.proxy_hostname("t", "qemu:///system"), "qemu:system/t")
        with self.assertRaises(vmssh.VmsshError):
            vmssh.proxy_hostname("t", "qemu+ssh://far/system")
        self.assertNotIn("ProxyCommand", vmssh.render_host_conf("t", "127.0.0.1", 2222, "a", "/k"))

    def test_conf_path_quoted(self):
        self.assertEqual(vmssh.conf_path("/h/a b/k%x"), '"/h/a b/k%%x"')
        for bad in ('/h/a"b', "/h/a\\b", "/h/${X}/k"):
            with self.assertRaises(vmssh.VmsshError):
                vmssh.conf_path(bad)
        conf = vmssh.render_host_conf("t", "127.0.0.1", 2222, "a", "/k/t")
        self.assertIn('IdentityFile "/k/t"', conf)

    def test_names_checked_before_paths(self):
        for bad in ("../x", "a/b", ".."):
            with self.assertRaises(vmssh.VmsshError):
                vmssh.remove_one(bad)
            with self.assertRaises(vmssh.VmsshError):
                vmssh.cmd_forget(vmssh.build_parser().parse_args(["forget-hostkey", bad]))

    def test_remove_refuses_other_uri(self):
        vmssh.save_state("u1", {"vm": "u1", "uri": "qemu:///elsewhere"})
        with self.assertRaises(vmssh.VmsshError) as e:
            vmssh.remove_one("u1")
        self.assertIn("VMSSH_URI=qemu:///elsewhere", str(e.exception))
        self.assertTrue(vmssh.state_path("u1").exists())

    def test_clean_text(self):
        self.assertEqual(vmssh.clean_text("ls -la\n", False), "ls -la")
        with self.assertRaises(vmssh.VmsshError):
            vmssh.clean_text("a\nb", False)
        self.assertEqual(vmssh.clean_text("a\nb", True), "a\nb")
        with self.assertRaises(vmssh.VmsshError):
            vmssh.clean_text("x" * (vmssh.MAX_TYPE + 1), False)

    def test_write_private_mode(self):
        p = Path(_tmp) / "sub" / "f.conf"
        vmssh.write_private(p, "x")
        self.assertEqual(p.stat().st_mode & 0o777, 0o600)

    def test_host_re(self):
        for ok in ("10.0.0.5", "fe80::1%br0", "lab-box.local"):
            self.assertTrue(vmssh.HOST_RE.match(ok))
        for bad in ("a b", "x\nProxyCommand id", "a;b", ""):
            self.assertFalse(vmssh.HOST_RE.match(bad))

    def test_port_arg(self):
        self.assertEqual(vmssh.port_arg("22"), 22)
        for bad in ("0", "65536", "-1"):
            with self.assertRaises(Exception):
                vmssh.port_arg(bad)

    def test_parser(self):
        a = vmssh.build_parser().parse_args(["setup", "lab", "--passt", "--method", "disk"])
        self.assertTrue(a.passt)
        self.assertEqual(a.method, "disk")


if __name__ == "__main__":
    unittest.main()
