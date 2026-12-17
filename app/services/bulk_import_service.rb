# frozen_string_literal: true

class BulkImportService < BaseService
  def call(import)
    @import  = import
    @account = @import.account

    case @import.type.to_sym
    when :following
      import_follows!
    when :blocking
      import_blocks!
    when :muting
      import_mutes!
    when :domain_blocking
      import_domain_blocks!
    when :bookmarks
      import_bookmarks!
    when :lists
      import_lists!
    when :custom_filters
      import_custom_filters!
    end

    @import.finish_processing!
  rescue
    @import.finish_processing!(force: true)

    raise
  end

  private

  def extract_rows_by_acct
    local_domain_suffix = "@#{Rails.configuration.x.local_domain}"
    @import.stored_rows.index_by { |row| row.data['acct'].delete_suffix(local_domain_suffix) }
  end

  def import_follows!
    rows_by_acct = extract_rows_by_acct

    if @import.overwrite?
      Relationships::Follows::Audience.following_batches(@account.id).lazy.flat_map(&:itself).each do |followee|
        row = rows_by_acct.delete(followee.acct)

        if row.nil?
          UnfollowService.new.call(@account, followee)
        else
          row.destroy
          @import.processed_items += 1
          @import.imported_items += 1

          # Since we're updating the settings of an existing relationship, we can safely call
          # FollowService directly
          FollowService.new.call(@account, followee, reblogs: row.data['show_reblogs'], notify: row.data['notify'], languages: row.data['languages'])
        end
      end

      # Save pending infos due to `overwrite?` handling
      @import.save!
    end

    Import::RowWorker.push_bulk(rows_by_acct.values) do |row|
      [row.id]
    end
  end

  def import_blocks!
    rows_by_acct = extract_rows_by_acct

    if @import.overwrite?
      @account.blocking.each do |blocked_account|
        row = rows_by_acct.delete(blocked_account.acct)

        if row.nil?
          UnblockService.new.call(@account, blocked_account)
        else
          row.destroy
          @import.processed_items += 1
          @import.imported_items += 1
          BlockService.new.call(@account, blocked_account)
        end
      end

      # Save pending infos due to `overwrite?` handling
      @import.save!
    end

    Import::RowWorker.push_bulk(rows_by_acct.values) do |row|
      [row.id]
    end
  end

  def import_mutes!
    rows_by_acct = extract_rows_by_acct

    if @import.overwrite?
      @account.muting.each do |muted_account|
        row = rows_by_acct.delete(muted_account.acct)

        if row.nil?
          UnmuteService.new.call(@account, muted_account)
        else
          row.destroy
          @import.processed_items += 1
          @import.imported_items += 1
          MuteService.new.call(@account, muted_account, notifications: row.data['hide_notifications'])
        end
      end

      # Save pending infos due to `overwrite?` handling
      @import.save!
    end

    Import::RowWorker.push_bulk(rows_by_acct.values) do |row|
      [row.id]
    end
  end

  def import_domain_blocks!
    domains = @import.stored_rows.map { |row| row.data['domain'] }

    if @import.overwrite?
      AccountDomainBlock.each_for_account(@account.id) do |domain_block|
        domain = domains.delete(domain_block.domain)

        domain_block.destroy if domain.nil?
      end
    end

    @import.discard_stored_rows!
    domains.each { |domain| @account.block_domain!(domain) }
    @import.update!(processed_items: @import.total_items, imported_items: @import.total_items)

    AfterAccountDomainBlockWorker.push_bulk(domains) do |domain|
      [@account.id, domain]
    end
  end

  def import_bookmarks!
    rows_by_uri = @import.stored_rows.index_by { |row| row.data['uri'] }

    if @import.overwrite?
      BookmarkRepository.each_account_batch(@account.id, with_statuses: true) do |bookmarks|
        bookmarks.each do |bookmark|
          row = rows_by_uri.delete(ActivityPub::TagManager.instance.uri_for(bookmark.status))

          if row.nil?
            BookmarkRepository.destroy(bookmark, account: @account)
          else
            row.destroy
            @import.processed_items += 1
            @import.imported_items += 1
          end
        end
      end

      # Save pending infos due to `overwrite?` handling
      @import.save!
    end

    Import::RowWorker.push_bulk(rows_by_uri.values) do |row|
      [row.id]
    end
  end

  def import_lists!
    rows = @import.stored_rows
    included_lists = rows.map { |row| row.data['list_name'] }.uniq

    if @import.overwrite?
      Lists::List.owned_ids_except_titles(@account.id, included_lists).each do |list_id|
        Lists::List.destroy_owned!(@account.id, list_id)
      end

      # As list membership changes do not retroactively change timeline
      # contents, simplify things by just clearing everything
      Lists::Membership.clear_owned_lists(@account.id)
    end

    included_lists.each do |title|
      Lists::List.find_or_create_by_title!(@account, title)
    end

    Import::RowWorker.push_bulk(rows) do |row|
      [row.id]
    end
  end

  def import_custom_filters!
    rows = @import.stored_rows

    FilterRepository.new(@account).destroy_all! if @import.overwrite?

    Import::RowWorker.push_bulk(rows) do |row|
      [row.id]
    end
  end
end
