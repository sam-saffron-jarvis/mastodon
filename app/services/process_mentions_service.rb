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

    Status.write do |_db|
      scan_text!
      assign_mentions!
    end
  end

  private

  def scan_text!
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

    @status.save! if @status.persisted?
  end

  def build_mention(mentioned_account)
    @status.build_mention(account: mentioned_account, silent: false)
  end

  def assign_mentions!
    unless @current_mentions.empty?
      mentioned_domains = @current_mentions.filter_map { |m| m.account.domain }.uniq
      blocked_domains = Set.new(mentioned_domains.empty? ? [] : blocked_domains_for(mentioned_domains))
      mentioned_account_ids = @current_mentions.map(&:account_id)
      blocked_account_ids = Set.new(blocked_account_ids_for(mentioned_account_ids))

      dropped_mentions, @current_mentions = @current_mentions.partition do |mention|
        blocked_account_ids.include?(mention.account_id) || blocked_domains.include?(mention.account.domain)
      end
      dropped_mentions.each do |mention|
        if mention.persisted?
          mention.destroy
        else
          mention.mark_destroyed
        end
      end
    end

    unless @status.persisted?
      @status.mentions = @current_mentions.uniq
      return
    end

    @current_mentions.each do |mention|
      mention.status_id = @status.id
      mention.save! if mention.new_record? || mention.silent == false
    end

    removed_mentions = @previous_mentions - @current_mentions
    silence_mentions(removed_mentions) unless removed_mentions.empty?
    @status.reset_active_mentions if @status.respond_to?(:reset_active_mentions)
  end

  def blocked_domains_for(domains)
    AccountDomainBlock.where(account_id: @status.account_id, domain: domains).pluck(:domain)
  end

  def blocked_account_ids_for(account_ids)
    @status.account.block_relationships.where(target_account_id: account_ids).pluck(:target_account_id)
  end

  def silence_mentions(mentions)
    ids = mentions.filter_map(&:id)
    return if ids.empty?

    Status.write do |db|
      StatusGraphQueries::SilenceMentions.call(db, ids: ids, updated_at: Time.now.utc.floor(6))
    end
  end

  def mention_undeliverable?(mentioned_account)
    mentioned_account.nil? || (!mentioned_account.local? && !mentioned_account.activitypub?)
  end
end
