# Project review agents

HGD Link uses specialized, read-only review agents before releases and major
refactors. Definitions live in `.zcode/agents/` (ZCode-compatible) and can be
used by contributors with an AI coding agent.

| Agent | Scope | Output |
| --- | --- | --- |
| `remote-architect` | service boundaries, duplication, concurrency, testability | P0/P1/P2 findings + incremental refactor plan |
| `remote-product` | two-computer self-use: saved devices, unattended access, discovery, permissions | product gaps + minimal implementation |
| `remote-performance` | 4K/60, 120fps, UDP, input latency, audio, CPU/memory | measured vs theoretical, hot-path fixes |
| `remote-security` | auth, transport, TCC, input injection, file paths, clipboard | severity + proof/fix |
| `remote-qa` | self-test coverage, two-Mac matrix, honest acceptance | check/cross table + release checklist |
| `windows-port` | Windows host+client parity, API mapping, test matrix | milestones + no-fake policy |
| `release-maintainer` | version/docs/site/release/privacy/CI | release checklist |
| `accessibility-i18n` | VoiceOver, keyboard-only, contrast, Chinese/English UI, site accessibility | P0/P1/P2 labels + localization plan |
| `protocol-fuzz` | framing, UDP reassembly, auth, file metadata, input bounds, pre-auth DoS | failure/attack table + local tests |
| `license-deps` | SPM deps, Apple frameworks, assets, codecs, MIT obligations | license inventory + release checklist |

Rules for all agents:

- Read-only; they do not edit code.
- Cite `file:line`; distinguish measured from theoretical.
- Never mark a feature passed without evidence.
- Never suggest bypassing macOS TCC or publishing a placeholder Windows build.
- Do not include personal data, connection codes, IPs, or hostnames in reports.
