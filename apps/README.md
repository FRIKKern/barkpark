<!-- doc-tier: human | canonical-for: apps-index | budget: 200tok -->
# apps/

Two apps. They share no code with each other.

| App | What it is | CI gate |
|---|---|---|
| [`mobile/`](mobile/README.md) | Barkpark's Expo / React Native app: tasks, chat and papers | `.github/workflows/mobile.yml` |
| [`hundesteder/`](hundesteder/README.md) | Hundesteder.no, a Next.js directory of dog-friendly places | `.github/workflows/hundesteder.yml` |

Each gate runs only when files it watches change, and neither is a required check.
