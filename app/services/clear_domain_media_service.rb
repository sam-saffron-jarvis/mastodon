# frozen_string_literal: true

class ClearDomainMediaService < BaseService
  attr_reader :domain_block

  def call(domain_block)
    @domain_block = domain_block
    clear_media! if domain_block.reject_media?
  end

  private

  def clear_media!
    clear_account_images!
    clear_account_attachments!
    clear_emojos!
  end

  def clear_account_images!
    blocked_domain_accounts.reorder(nil).find_in_batches do |accounts|
      AttachmentBatch.new(Account, accounts).clear
    end
  end

  def clear_account_attachments!
    domains = Instance.by_domain_and_subdomains(blocked_domain).pluck(:domain)
    after_id = 0
    loop do
      rows = DomainBlock.read { |db| DomainBlockQueries::MediaBatch.call(db, domains:, after_id:) }
      break if rows.empty?

      attachments = rows.map { |row| MediaAttachment.instantiate(row.to_h) }
      AttachmentBatch.new(MediaAttachment, attachments).clear
      after_id = rows.last.id
    end
  end

  def clear_emojos!
    emojis_from_blocked_domains.find_in_batches do |custom_emojis|
      AttachmentBatch.new(CustomEmoji, custom_emojis).delete
    end
  end

  def blocked_domain
    domain_block.domain
  end

  def blocked_domain_accounts
    Account.by_domain_and_subdomains(blocked_domain)
  end

  def emojis_from_blocked_domains
    CustomEmoji.by_domain_and_subdomains(blocked_domain)
  end
end
