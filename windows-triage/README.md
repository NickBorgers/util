# 🔎 windows-triage

Checks a Windows PC for malware with an AI agent, without signing in to any account on that
PC. The agent is [Pi](https://pi.dev). It talks to an OpenAI-compatible model endpoint that
you run on your own network and that needs no login.

## Build

```bash
./build.sh http://triage.example.net        # model API defaults to <site>/v1
./build.sh http://triage.example.net http://llm.example.net:4000/v1
```

This writes `dist/site`. It holds a web page, an installer script, and one kit each for x64
and ARM64 Windows. Your address is written into the kit at build time. `dist/` is ignored by
Git, so the address never enters this repo. Serve `dist/site` with any web server.

The model names are in `kit/agent/models.json`. Change them to match your endpoint, and
change `defaultModel` in `settings.json` and `MODEL` in `start.cmd` too.

## Use

On the PC, open the site and follow the page. It shows one command for Terminal (Admin). The
installer puts the kit in `C:\Program Files\pc-triage` and starts it.

1. `collect.ps1` saves read-only evidence as text files. This can take several minutes.
   It keeps complete copies in `evidence\full`, a filtered copy for the model, and a list of
   leads from simple rules in `00-flags.txt`. The rules run on the complete copies.
2. Pi reads the evidence and reports. It asks you before it runs any command.
3. To start again, run `start.cmd` as administrator. Add a model name to use another model.
   Or run the install command again. It installs the current kit, and keeps the evidence and
   chats. To collect fresh evidence, delete the `evidence` folder first.
4. To remove everything, delete `C:\Program Files\pc-triage`.

## Status reports

The installer, collector and agent post one JSON line per step to `<site>/report`: the step,
the result, timings, and error text. Pi's final answers are posted too, so the findings reach
your log. No evidence files are sent, but an answer or an error can quote names, paths and
commands from the PC.

Passwords and tokens are replaced with `[hidden]` in the evidence and again in what is posted.
The patterns are in `kit/secrets.json`. They can miss some, so treat the log as sensitive. A web server that logs the request body is enough to receive
them. With a plain static server the posts fail and nothing else changes.

## Safety

- **You approve every command.** Pi has no approval prompts, so
  `kit/agent/extensions/approve.ts` adds them. Only reading files and listing folders skip
  the prompt. The extension is not a sandbox: a command you approve runs as administrator.
- **Evidence goes to your model endpoint.** It includes typed commands, file names and
  installed programs. Use a local model if that matters.
- **Use a trusted network.** The site is plain HTTP. The checksum in the installer finds a
  damaged download, not an attacker who can change your network traffic.
- **A result with no findings is not proof.** Malware with deep access can hide from tools
  that run inside Windows. Run a Microsoft Defender Offline scan as well.

Pi is pinned by version and SHA-256 in `build.sh`. Autoruns comes from Microsoft at build
time, and its signature is checked on the PC. Do not publish `dist/`: the Sysinternals
license does not allow redistribution.
