# frozen_string_literal: true

class ProcessMentionsService < BaseService
  include Payloadable

  # Scan status for mentions and fetch remote mentioned users,
  # and create local mention pointers.
  def call(status)
    @status = status
    return unless @status.local?

    @previous_mentions = @status.mentions.to_a.dup.compact
    @current_mentions = []

    Status.write do |db, transaction|
      scan_text!(db, transaction)
      Posting::Mentions.reconcile_scan(@status, previous: @previous_mentions, current: @current_mentions)
    end
  end

  private

  def scan_text!(db = nil, transaction = nil)
    @status.text = @status.text.gsub(Account::MENTION_RE) do |match|
      username, domain = Regexp.last_match(1).split('@')

      domain = if TagManager.instance.local_domain?(domain)
                 nil
               else
                 TagManager.instance.normalize_domain(domain)
               end

      mentioned_account = Account.find_remote(username, domain)

      next match if mentioned_account&.local? && !(mentioned_account.user_confirmed? && mentioned_account.user_approved?)

      if mention_undeliverable?(mentioned_account)
        begin
          mentioned_account = ResolveAccountService.new.call(Regexp.last_match(1))
        rescue Webfinger::Error, *Mastodon::HTTP_CONNECTION_ERRORS, Mastodon::UnexpectedResponseError
          mentioned_account = nil
        end
      end

      next match if mention_undeliverable?(mentioned_account) || mentioned_account&.unavailable?

      mention = @previous_mentions.find { |x| x.account_id == mentioned_account.id }
      mention ||= @current_mentions.find { |x| x.account_id == mentioned_account.id }
      mention ||= build_mention(mentioned_account)

      mention.silent = false
      @current_mentions << mention

      "@#{mentioned_account.acct}"
    end

    Posting::Mentions.commit_scan!(@status, db:, transaction:) if @status.persisted?
  end

  def build_mention(mentioned_account)
    @status.build_mention(account: mentioned_account, silent: false)
  end

  def mention_undeliverable?(mentioned_account)
    mentioned_account.nil? || (!mentioned_account.local? && !mentioned_account.activitypub?)
  end
end
