# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **Chatta over an OpenAI-compatible API.** Settings › Chatta › Chat provider › OpenAI-compatible API sends Chat mode straight to a Chat Completions endpoint: Ollama, LM Studio, llama.cpp or a hosted provider. Enter the base URL with its version path (`http://localhost:11434/v1`), the model ID and, if the endpoint needs one, an API key. Configure Ting and `chatta:` micro-app steps still use the ACP agent (#115, Андрей).
- **Same replies and history as the agent chat.** Direct API replies render Markdown while they stream, double-click or Copy Markdown copies the raw text, and ↑/↓ recall earlier prompts.
- **Model servers on your network.** Plain HTTP works for this Mac, private and link-local addresses and `.local` names such as `http://studio.local:11434/v1`; every other host needs HTTPS, and redirects are not followed. macOS asks for Local Network access the first time Ting connects to a server on your network.
- **Keys stay with their endpoint.** The API key is kept in Keychain for one endpoint. Saving another endpoint removes the old key; a failed save keeps the previous connection and its key.
- **Clear network errors.** The transcript tells apart Local Network access denied, a refused connection and a timeout.

Thanks to Андрей (@lost-illusion).
