# frozen_string_literal: true

require 'rails_helper'
require 'mastodon/cli/maintenance'

RSpec.describe Mastodon::CLI::Maintenance::BookmarkRows do
  let(:account) { Fabricate(:account) }
  let(:main_status) { Fabricate(:status) }
  let(:duplicate_status) { Fabricate(:status) }
  let(:connection) { ActiveRecord::Base.connection }

  it 'moves bookmark rows to the main status' do
    bookmark = BookmarkRepository.create_or_find!(account: account, status: duplicate_status)

    described_class.move(connection, :status_id, duplicate_status.id, main_status.id)

    expect(BookmarkRepository.find_entry(bookmark.id).status_id).to eq(main_status.id)
  end

  it 'skips a row that would duplicate the main pair', :aggregate_failures do
    kept = BookmarkRepository.create_or_find!(account: account, status: main_status)
    duplicate = BookmarkRepository.create_or_find!(account: account, status: duplicate_status)

    described_class.move(connection, :status_id, duplicate_status.id, main_status.id)

    expect(BookmarkRepository.find_entry(kept.id).status_id).to eq(main_status.id)
    expect(BookmarkRepository.find_entry(duplicate.id).status_id).to eq(duplicate_status.id)
  end

  it 'does nothing for a status with no bookmarks' do
    expect { described_class.move(connection, :status_id, duplicate_status.id, main_status.id) }
      .to_not(change { BookmarkRepository.count_for_account(account.id) })
  end
end
