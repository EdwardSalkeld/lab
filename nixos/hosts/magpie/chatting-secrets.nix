# Secrets for the chatting handler and worker, as env files that fourth pushes
# from the secrets store (docs/lab-secrets.md). Each is one store entry holding
# the whole file's VAR=value lines. The config JSON (chatting-config.nix)
# refers to these by env-var name.
#
# magpie_chatting_handler_env: CHATTING_IMAP_PASSWORD, CHATTING_SMTP_PASSWORD,
#   CHATTING_TELEGRAM_BOT_TOKEN, CHATTING_PERSONAL_JMAP_TOKEN,
#   CHATTING_GITHUB_WEBHOOK_SECRET, CHATTING_LEDGER_INGEST_TOKEN,
#   CHATTING_LEDGER_AGENT_TOKEN.
# magpie_chatting_worker_env: BILLY_MEMORY_SECRET_PASSPHRASE, TYPESAFE_API_KEY.
{
  alcachofa.labSecrets.files = {
    "chatting-handler.env" = {
      content = "magpie_chatting_handler_env";
      owner = "handler";
      group = "handler";
      restartUnits = [ "chatting-handler.service" ];
    };
    "chatting-worker.env" = {
      content = "magpie_chatting_worker_env";
      owner = "worker";
      group = "worker";
      restartUnits = [ "chatting-worker.service" ];
    };
  };
}
