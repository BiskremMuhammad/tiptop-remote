# The team

The owner talks to the CTO. The CTO is the main session. Everyone else is an agent with written rules in `.claude/agents/`. They remember nothing between tasks, so Linear and this repo are the memory.

## How a change travels

1. **Task.** It is in Linear, says when it is done, who builds it and who reviews it.
2. **Build.** One engineer, one branch, one work copy. Tests come with it.
3. **Review.** Everyone the table below asks for. A reviewer never wrote any of it, runs it instead of only reading it, and reports what they did not check.
4. **CTO.** Reads the change and every review, and decides about each finding: fixed now, or a Linear task with a reason. Anything a reviewer calls serious goes back to step 2, and that reviewer looks again.
5. **Owner.** Gives the final OK. Only then it is merged.
6. **Seen working** on a real device. Only then the task is Done.

**Never give this Mac's real Secure Enclave damaged, shortened, foreign or made-up key data**, in no test, script or probe, reviewers included. It crashed the owner's Mac twice. Use a pretend chip.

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
