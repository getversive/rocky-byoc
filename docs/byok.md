# Test your own model keys

## Choose a test <!-- byok -->

You can test a model key without a sandbox, Terraform or a GitHub token. Use a new, limited test key for one provider at a time. Check the provider’s API billing page, available credits, model access and rate limits before sending a request. The provider can charge for real tests. Keep secrets out of command lines, Git, screenshots and checklist notes.

Sign in to [Rocky](https://rocky.getversive.com/) with GitHub and open a workspace where you are an owner or administrator. All steps in this guide work in the browser. No setup kit, local installation or access to Rocky’s source code is needed.

For OpenAI or Anthropic, start in [Models & engine](https://rocky.getversive.com/console/setup/agent). For Gemini and other hosted models, select the appropriate provider below and use [Model providers](https://rocky.getversive.com/console/settings/model-providers). You only need one model to start.

## OpenAI and GPT-6.3 Astra <!-- openai -->

Sign in to the [OpenAI API platform](https://developers.openai.com/api/docs/guides/api-keys), select your organization and create a dedicated project. Set up API billing and a project budget alert. Under **API keys**, create a project secret key allowed to call Responses and read model information. Store the full secret when it is shown. A ChatGPT sign-in is a different Rocky option.

In **Models & engine** choose **OpenAI API key**, paste the project key and save. Check model availability for that project. For sandbox sessions select **OpenAI Codex**, then choose `gpt-6.3-astra` and **Codex effort** under Advanced if available. If the project lacks access, choose a model it supports and start with the default effort.

## Anthropic and Claude <!-- anthropic -->

Open the Claude Console, select or [create a workspace](https://support.claude.com/en/articles/9796807-create-and-manage-workspaces-in-the-claude-console), [set up API credits](https://support.claude.com/en/articles/8977456-how-do-i-pay-for-my-claude-api-usage) and check the workspace spending limits. In **API keys**, create a key for that workspace. In **Models & engine** choose **Anthropic API key**, paste the workspace API key and save. Keep admin keys and subscription tokens out of this field. For sandbox sessions select **Claude Code** and use the model ID available to your workspace. Start with the default effort, then choose a [supported effort level](https://platform.claude.com/docs/en/build-with-claude/effort) in Advanced.

## Verify an OpenAI or Anthropic key <!-- stored -->

Reload **Models & engine**, check the masked key hint and click **Test stored credentials**. Confirm the verified message names the intended key. This checks access. To test an actual review follow the GitHub steps below. For Gemini and other connected models, use **Test and add** instead.

## Get a hosted model key <!-- hosted -->

For each provider below, create a dedicated test API key in the indicated account or project. Set up billing or confirm free quota there. Pick an available chat model supporting streaming and tool calls, then copy its exact model ID from the provider’s model page. Use the connection and model test below for each one.

**OpenRouter** — Open [Keys](https://learn.openrouter.ai/courses/first-request/create-an-api-key), create a key with a small spend limit and copy it once. Choose an available model and copy its full provider/model slug.

**Fireworks AI** — Select the account in [Fireworks](https://docs.fireworks.ai/getting-started/quickstart), open Settings → API keys and create a key. Choose a serverless model and copy the full model path.

**Together AI** — In the [Together project](https://docs.together.ai/docs/quickstart) open API Keys and generate a key. Choose an available serverless chat model including its namespace.

**Baseten** — Use the [account API keys](https://app.baseten.co/settings/api_keys) and choose a model from [Model APIs](https://www.baseten.co/products/model-apis/). For a separately hosted dedicated endpoint use the compatible endpoint instructions below.

**DeepInfra** — Create a token in [API Keys](https://deepinfra.com/dash/keys) and copy a text generation model ID from its OpenAI-compatible example.

**Groq** — Use the [GroqCloud developer console](https://console.groq.com/docs/quickstart), select the organization, open API Keys and create one. Copy an active chat model ID.

**Cerebras** — Select the project in [Cerebras Cloud](https://inference-docs.cerebras.ai/quickstart), create an API key and choose an inference model available to that project.

**Nebius Token Factory** — In [Token Factory](https://docs.tokenfactory.nebius.com/quickstart), open API keys and issue a key for inference. Use a model ID from the model catalog.

**Novita AI** — Create a key in [Key Management](https://novita.ai/settings/key-management) and copy the model ID from an available chat completion example.

**SambaNova** — Open [SambaCloud](https://docs.sambanova.ai/cloud/docs/get-started/quickstart), create an inference API key and choose a supported chat model from the playground.

**Hugging Face Inference Providers** — Create a [fine-grained access token](https://huggingface.co/docs/inference-providers/main/en/guides/first-api-call) with **Make calls to Inference Providers**. Pick a chat model served by an enabled inference provider.

**xAI** — In the [developer console](https://docs.x.ai/docs/quickstart), select the team, enable API billing, create an API key for chat and choose a model available to the team.

## Cloud model services <!-- cloud-models -->

These services need model API credentials separate from the credentials for running VMs. You can test them without setting up a Rocky sandbox.

**Google Gemini API** — In [Google AI Studio](https://ai.google.dev/gemini-api/docs/api-key) choose API keys, create or import a project and generate a Gemini API key. Check project quota and billing, then use a Gemini model ID supported by the OpenAI-compatible chat API. The GCE controller JSON belongs only in Sandboxes.

**Amazon Bedrock** — Select a region, enable access to a model that supports the OpenAI Chat Completions route and complete any model access form. Create a dedicated [Bedrock API key](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys-generate.html) with a limited lifetime. Enter the Bedrock key and the same AWS region in Rocky, then the exact Bedrock model ID. Use the long-term key option for a persistent connection and revoke after testing.

**Azure OpenAI and Azure AI Foundry** — Start with an active Azure subscription. [Create a resource and deploy a model](https://learn.microsoft.com/en-us/azure/ai-foundry/quickstarts/get-started-code) with available quota. In **Keys and Endpoint** copy one resource key and the first hostname segment. For `NAME.openai.azure.com` choose **Azure OpenAI**. For `NAME.services.ai.azure.com` choose **Azure AI Foundry**. Enter only `NAME` as the resource and the exact **deployment name** as the model ID. See [Foundry endpoints](https://learn.microsoft.com/en-us/azure/ai-studio/ai-services/concepts/endpoints).

**OpenAI-compatible endpoint** — Deploy a chat model on a trusted service accessible over HTTPS from Rocky. Enter its API base URL, including `/v1` if required, without `/chat/completions`. Enter the server’s bearer key if required and the model name served there. Confirm streaming and tool calls are supported.

## Test a connected model <!-- connected -->

Open **Model providers** from **Models & engine**. Choose the provider, click **Connect**, enter its key and any region, resource or endpoint above, then save. Use **Check now** if available. Some services do not list models. A missing list alone is inconclusive.

Choose **Add a model**, select the model or type the exact ID. Set a short name such as `smoke-model` and a label. Verify the context window and thinking support against the provider. Pick **Thinking effort** for models with reasoning levels. Rocky’s pi engine uses the nearest supported level. Some providers ignore effort.

Click **Test and add** or **Test** on an existing model. This sends a real, potentially billable request. Look for a successful test and a confirmed tool call before relying on the model for tools. A text-only response leaves tool support unverified. Reload and check the effort setting. To use the model in a sandbox, make it the default for pi and choose pi under **Models & engine**. The case coordinator may still require managed Claude or a separate Anthropic API key.

## Try one automatic review <!-- review -->

Install the Rocky GitHub App on a disposable test repository. Check the workspace repository list before enabling automatic reviews. If it includes other repositories, use an isolated workspace first. A live review can incur model charges and post feedback on GitHub.

Open [Setup](https://rocky.getversive.com/console/setup#instant-reviews). Under **Automatic PR code reviews**, choose your own key or the connected model under **Review model**. Set **Reasoning effort** to **Provider default** first, or choose a supported level. Choose **Enable automatic code reviews** and reload to confirm the model and effort. This review reads the diff without starting a VM.

Open a new, non-draft pull request in the test repository with a small intentional mistake. Check for a review on that commit and verify the model provider’s usage page. If a review is missing, check the GitHub App installation, repository selection, model access and billing. Close the test PR without merging. Disable automatic reviews when finished if they were previously off.

## Fix errors and clean up <!-- cleanup -->

Check invalid or expired keys for 401, permissions and model entitlement for 403, ID or deployment name for 404, unsupported effort for 400 and billing or rate limits for 429. Retry one request using the provider default where available.

Inspect the provider’s usage and billing for the test key. Restore the previous default model, remove the temporary model and connection or workspace key from Rocky, revoke the key at the provider. Remove any paid deployment created just for the test.
