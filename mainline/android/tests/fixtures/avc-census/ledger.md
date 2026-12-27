## Domain denials (count against the rule)

| # | Group (scontext -> tcontext:tclass {perm}) | Seen in | Disposition | Note |
|---|---|---|---|---|
| 1 | system_suspend -> sysfs:file {read} (276) | p1222d | fixed | |
| 30 | doha_spk_prot -> kmsg_device / kmsg_debug_device:chr_file {getattr} (27) | p1223c (permissive 0) | fixed by PR 478 | |
| 10 | doha_usb_bind -> configfs:dir {write, add_name}, configfs:file {create} (35) | p1220c, p1221a | fixed in `aa9648e` (dontaudit, harmless) | |
| 31 | untrusted_app -> kmsg_device:chr_file {write} | p1222e | not a denial: only in the `avc-triage.py` fixture | |

## Shell-harness denials (don't count)

| Group | Seen in | Disposition | Note |
|---|---|---|---|
| shell -> kernel:system {syslog_read} (206) | 26 images | leave | `dmesg` as the shell user |
| shell -> net_data_file:dir {search} (35) | 20 images | leave | `ls /data/misc/net` |

## Counts
