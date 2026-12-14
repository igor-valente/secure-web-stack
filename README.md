# secure-web-stack

![NGINX](https://img.shields.io/badge/NGINX-1.30.8-009639?logo=nginx&logoColor=white)
![Apache](https://img.shields.io/badge/Apache%20httpd-2.4.71-D22128?logo=apache&logoColor=white)
![Docker Compose](https://img.shields.io/badge/Docker%20Compose-2496ED?logo=docker&logoColor=white)
![Fail2ban](https://img.shields.io/badge/Fail2ban-1.1.1-555555)
![TLS](https://img.shields.io/badge/TLS-1.2%20%7C%201.3-success)
![License: MIT](https://img.shields.io/badge/license-MIT-blue)

A hardened web stack in Docker Compose: **NGINX** as a TLS reverse proxy in front of an **Apache** backend, with security headers, rate limiting and **Fail2ban** banning abusive clients at the host firewall.

Personal lab project, built to learn how a public-facing web server is protected in practice.

## Architecture

```mermaid
flowchart LR
    C[Client] -- "HTTP :80 → 301" --> N
    C -- "HTTPS :443 (TLS 1.2/1.3)" --> N["NGINX reverse proxy<br/>TLS · headers · rate limit"]
    N -- "HTTP on internal Docker network" --> A["Apache httpd<br/>no published ports"]
    N -- "error.log (rate-limit hits)" --> F[Fail2ban]
    F -- "ban IP in DOCKER-USER chain" --> FW[(Host firewall)]
    FW -. "blocks banned client" .-> C
    classDef proxy fill:#009639,color:#fff,stroke:#00632a
    classDef backend fill:#D22128,color:#fff,stroke:#8f1519
    classDef security fill:#f5a623,color:#000,stroke:#b37400
    class N proxy
    class A backend
    class F,FW security
```

- Only NGINX publishes ports. Apache is reachable **only through the proxy**.
- TLS ends at NGINX. NGINX → Apache is plain HTTP on a private Docker network inside the same host.
- Fail2ban reads the NGINX error log. When a client hits the rate limit too often, it is banned in the host firewall.

## Security controls

| Control | Where | Evidence |
|---|---|---|
| Apache not exposed, single entry point | `docker-compose.yml` | `02`, `03`, `04`, `14` |
| HTTP → HTTPS redirect (301) | `default.conf` | `05` |
| TLS 1.2 / 1.3 only, HTTP/2 | `default.conf` | `06`, `07` |
| TLS 1.2 ciphers: Mozilla "intermediate" (AEAD + forward secrecy) | `default.conf` | `13a` → `13`, `15` |
| HSTS, CSP, X-Frame-Options, nosniff, Referrer-Policy, Permissions-Policy | `default.conf` | `08`, `10` |
| NGINX version hidden (`server_tokens off`) | `default.conf` | `09`, `14` |
| Rate limiting: 10 req/s per IP, burst 20, HTTP 429 | `default.conf` | `11`, `12` |
| Fail2ban: 10 rate-limit hits in 60 s → 10 min ban | `fail2ban/jail.d/` | `16` – `20` |
| Private key never committed | `.gitignore` | `01` |

All evidence files are in [`docs/evidence/`](docs/evidence/). Each file has the exact command and its real output.

## Requirements

- Linux host with Docker Engine and Docker Compose v2 (Fail2ban changes the host's iptables rules)
- `openssl` and `curl`
- Ports 80 and 443 free

Pinned images: `nginx:1.30.8-alpine`, `httpd:2.4.71-alpine`, `crazymax/fail2ban:1.1.1`.

## How to run

```bash
git clone https://github.com/igor-valente/secure-web-stack.git
cd secure-web-stack
./scripts/gen-cert.sh        # self-signed certificate for localhost (not committed)
docker compose up -d
curl -kI https://localhost   # expect: HTTP/2 200
./scripts/burst-test.sh      # expect: a mix of 200 and 429
```

Stop with `docker compose down`.

## Results

**Only NGINX is reachable from outside**, and it does not show its version:

```console
$ nmap -sV -p 80,443,8080,8443 localhost
PORT     STATE  SERVICE    VERSION
80/tcp   open   http       nginx
443/tcp  open   ssl/http   nginx
8080/tcp closed http-proxy
8443/tcp closed https-alt
```

**The server refuses old TLS versions:**

```console
$ openssl s_client -brief -connect localhost:443 -tls1_1 -cipher DEFAULT@SECLEVEL=0
...:error:0A00042E:SSL routines:ssl3_read_bytes:tlsv1 alert protocol version:...:SSL alert number 70
```

**Cipher hardening based on testssl.sh results.** The NGINX default ciphers still allowed CBC ciphers and RSA key exchange without forward secrecy. I limited TLS 1.2 to the Mozilla "intermediate" list and tested again:

```console
# before (13a-testssl-before-cipher-fix.txt)
 Obsoleted CBC ciphers (AES, ARIA etc.)            offered
 Strong encryption (AEAD ciphers) with no FS       offered (OK)
 LUCKY13 (CVE-2013-0169), experimental     potentially VULNERABLE, uses cipher block chaining (CBC) ciphers with TLS

# after (13-testssl.txt)
 Obsoleted CBC ciphers (AES, ARIA etc.)            not offered
 Strong encryption (AEAD ciphers) with no FS       not offered
 LUCKY13 (CVE-2013-0169), experimental     not vulnerable (OK)
```

nmap `ssl-enum-ciphers` rates every remaining cipher **A** (`15-nmap-ssl-ciphers.txt`).

> testssl.sh gives an overall grade **T** ("Grade capped to T. Issues with chain of trust (self signed)"). This is about certificate **trust**, not configuration: the certificate is self-signed on purpose for a local lab.

**Rate limiting** (50 fast requests):

```console
$ ./scripts/burst-test.sh
     26 200
     24 429
```

**Fail2ban bans the attacker.** Test from a separate VirtualBox VM on an isolated host-only network (`192.168.56.0/24`, lab only):

```console
# attacker VM: first burst → rate limited; then the IP is banned
$ ./burst-test.sh 50 https://192.168.56.1
     28 200
     22 429
$ ./burst-test.sh 10 https://192.168.56.1
     10 000
$ curl -sSk --max-time 5 https://192.168.56.1
curl: (7) Failed to connect to 192.168.56.1 port 443 after 0 ms: Could not connect to server
```

```console
# server: ban rule in the DOCKER-USER chain
$ sudo iptables -L f2b-nginx-limit-req -n
REJECT     0    --  192.168.56.10        0.0.0.0/0            reject-with icmp-port-unreachable
RETURN     0    --  0.0.0.0/0            0.0.0.0/0
```

Other clients are not affected during the ban (`20-others-not-affected.txt`), and the ban expires after 10 minutes (`Unban` in `17-fail2ban-ban.txt`).

## What I learned

- **Docker bypasses the normal host firewall.** Traffic to published ports goes through the `FORWARD` chain, not `INPUT`. Bans must go in the `DOCKER-USER` chain, or they have no effect.
- **Testing from `localhost` is misleading.** Local requests go through `docker-proxy`, so NGINX sees the Docker gateway IP (`172.19.0.1`), and Fail2ban ignores it with its `ignoreself` rule. A real test needs a client on another machine, so I used a VM on a host-only network.
- **Use tools to find what you don't know.** curl and openssl only check what I configured. testssl.sh found weak default ciphers that I didn't know about.
- **`add_header ... always`** is needed, or security headers are missing on error pages (like 502).
- **Hardening is a trade-off.** Removing CBC ciphers means Internet Explorer 11 on Windows 7/8.1 can no longer connect (IE 11 on Windows 10 still works).
- **Test scripts have bugs too.** `set -e` stopped my burst script at the first refused connection. I fixed it with `|| true`.

## Limitations and what I would improve

- **Self-signed certificate.** With a real domain: Let's Encrypt, OCSP stapling, and HSTS `includeSubDomains; preload`.
- **Per-IP rate limiting** can block many legitimate users behind one NAT IP (for example, a university network), and it does not stop distributed attacks (botnets). A CDN or WAF would be the next layer.
- **Fail2ban needs host privileges** (`network_mode: host`, `NET_ADMIN`). This is a conscious trade-off; the container does not publish any port.
- **Bans are temporary** (10 min) because IPs are shared and reassigned. Fail2ban's `recidive` jail could give longer bans to repeat offenders.
- Next steps: automate these checks in CI (GitHub Actions), send logs to a SIEM (e.g. Wazuh), and add `ipset` for large ban lists.

## Tools and versions

| Tool | Version |
|---|---|
| NGINX | 1.30.8 (alpine) |
| Apache httpd | 2.4.71 (alpine) |
| Fail2ban | 1.1.1 (`crazymax/fail2ban`) |
| testssl.sh | 3.3dev (development branch) |
| nmap | 7.94SVN |

## Repository structure

```
.
├── docker-compose.yml
├── nginx/
│   ├── conf.d/default.conf     # TLS, headers, rate limit, proxy
│   └── certs/                  # generated locally, git-ignored
├── apache/htdocs/index.html
├── fail2ban/jail.d/nginx-limit-req.local
├── scripts/
│   ├── gen-cert.sh             # self-signed certificate
│   └── burst-test.sh           # rate-limit test
└── docs/evidence/              # command outputs used in this README
```

## License

MIT — see [LICENSE](LICENSE).