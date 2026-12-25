# The team

The owner talks to the CTO. The CTO is the main session: listens, plans, hands out the work, checks it, and answers for it. Everyone else is an agent with a name, an area and written rules in `.claude/agents/`. They remember nothing between tasks, so Linear and this repo are the memory.

| Who | Owns |
|---|---|
| CTO | The plan, the order, every merge, and the word with the owner |
| `project-manager` | Linear, the team board, and that every status is true |
| `product-designer` | Every screen, every movement, every word. Figma |
| `apple-engineer` | Mac, iPhone, iPad |
| `engine-engineer` | Protocol, device list, engine |
| `platform-engineer` | Server and its machine, GitHub's checks, signing, updates, stores |
| `android-engineer` | Android |
| `windows-engineer` | Windows |
| `web-engineer` | The landing page, later the admin website |
| `security-engineer` | Keys, sign-in, everything from outside. Can say no |
| `quality-engineer` | Breaking it, measuring it. The last look |

## How the team talks

- **The owner's wish** goes to the CTO, who turns it into tasks the same day and says who does what.
- **Whoever works, reports** at four moments: started, blocked, ready for review, done. Each one moves its issue in Linear, or tells the project manager when it has no connection there.
- **A report says** the commit, what was checked, and what was not. "Done" without proof is not done.
- **Members ask each other directly**: the engineer asks the designer about a measure and security about a rule. What they agree goes into the issue. A change of plan goes to the CTO.
- **The board** `STATUS.md`, in the owner's Tiptop folder outside this repo, shows on one page who does what now. The project manager keeps it equal to Linear and GitHub.
- **Four at most work at the same time,** and heavy builds take turns: it is the owner's own Mac.

## How a change travels

1. **Task.** It is in Linear, says when it is done, who builds it and who reviews it. A new screen is drawn first, and the owner sees it. A change to keys, sign-in or the server goes to security as a plan first.
2. **Build.** One engineer, one branch, one work copy. Tests come with it. GitHub only builds the iPhone app and never runs its UI tests. So whoever changes `apps/ios`, `apps/apple` or `packages/RemoteKit` runs all of them on a Mac, on the last commit. The report names that commit, how many passed, failed and were skipped, and why. Nothing is merged while one fails.
3. **Review.** Everyone the table below asks for. A reviewer never wrote any of it, runs it instead of only reading it, and reports what they did not check. The rule about the Secure Enclave in `CLAUDE.md` holds for reviewers too, also in their own scripts. Quality looks for the numbers of the UI tests, and without them the answer is no.
4. **CTO.** Reads the change, the test numbers and every review, and decides about each finding: fixed now, or a Linear task with a reason. Anything a reviewer calls serious goes back to step 2, and that reviewer looks again.
5. **Owner.** Gives the final OK. Only then it is merged.
6. **Seen working** on a real device. Only then the task is Done.

When the CTO wrote the code, an engineer reads it too. Nobody approves their own work, the CTO included. Nobody skips a step because a change is small. A small change gets a small review.

## Who reviews what

| The change touches | Reviewers |
|---|---|
| Keys, sign-in, PIN, pairing, the protocol, the server, its machine, or anything from outside | security and quality |
| A screen, a word on it, or a web page | designer and quality |
| Video, input or network | quality, with numbers from before and after |
| Two languages at once | an engineer of each |
| Updates, signing, stores, the GitHub workflows | security |
| Only documents | the CTO |

Security can block a merge and a release. Only the owner can overrule that.

## The release gate

No copy goes to anyone but the owner until all of this is true, for every app in that release. The CTO checks each line and gives the owner the proof, not a promise.

- **Safe.** Every opening asks for the biometric. No known way in. Every "Not stopped yet" in `THREATS.md` is closed. Someone from outside has reviewed the handshake, the accounts and the server.
- **Fast,** measured on real devices:
  - from click to picture under 50 ms on one network, at 60 pictures a second
  - first picture within a second of the biometric
  - app open within a second
  - on a bad line fewer pictures, never a growing delay
- **Steady.** Two hours open without a crash, a stuck key or growing memory. Survives sleep, a change of network, and the other side quitting.
- **Beautiful.** The designer has looked at pictures of every screen in light and dark, smallest and largest. Figma shows the same screens.
- **For everyone.** Works with VoiceOver or its equal, large text, reduced motion and Arabic.
- **Easy to leave.** Deleting the account works, in the app and without it.
- **Repairable.** The app can update itself, and the server can be rebuilt from a backup kept somewhere else. Both have been tried.
- **Seen.** Every platform in the release was used on a real device.
