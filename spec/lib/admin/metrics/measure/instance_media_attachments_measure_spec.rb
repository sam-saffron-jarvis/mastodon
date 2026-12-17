# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::Metrics::Measure::InstanceMediaAttachmentsMeasure do
  subject { described_class.new(start_at, end_at, params) }

  let(:domain) { 'example.com' }

  let(:start_at) { 2.days.ago }
  let(:end_at)   { Time.now.utc }

  let(:params) { ActionController::Parameters.new(domain: domain) }

  let(:remote_account) { Fabricate(:account, domain: domain) }
  let(:remote_account_on_subdomain) { Fabricate(:account, domain: "foo.#{domain}") }

  before do
    travel_to 2.days.ago do
      # We specify the `id` because `travel_to` doesn't affect the database
      MediaAttachment.create!(account_id: remote_account.id, id: Mastodon::Snowflake.id_at(Time.now.utc), file: attachment_fixture('attachment.jpg'))
    end

    MediaAttachment.create!(account_id: remote_account.id, file: attachment_fixture('attachment.jpg'))
    MediaAttachment.create!(account_id: remote_account_on_subdomain.id, file: attachment_fixture('attachment.jpg'))
  end

  def stored_bytes(media)
    media.file_file_size.to_i + media.thumbnail_file_size.to_i
  end

  describe '#total' do
    context 'without include_subdomains' do
      it 'returns the expected number of accounts' do
        expected_total = MediaAttachment.each_for_account(remote_account.id).sum { |media| stored_bytes(media) }
        expect(subject.total).to eq expected_total
      end
    end

    context 'with include_subdomains' do
      let(:params) { ActionController::Parameters.new(domain: domain, include_subdomains: 'true') }

      it 'returns the expected number of accounts' do
        expected_total = [remote_account, remote_account_on_subdomain].sum do |account|
          MediaAttachment.each_for_account(account.id).sum { |media| stored_bytes(media) }
        end

        expect(subject.total).to eq expected_total
      end
    end
  end

  describe '#data' do
    it 'returns correct media_attachments counts' do
      expect(subject.data.size)
        .to eq(3)
      expect(subject.data.map(&:symbolize_keys))
        .to contain_exactly(
          include(date: 2.days.ago.midnight.to_time, value: expected_domain_only_total_on(2.days.ago).to_s),
          include(date: 1.day.ago.midnight.to_time, value: '0'),
          include(date: 0.days.ago.midnight.to_time, value: expected_domain_only_total_on(0.days.ago).to_s)
        )
    end

    def expected_domain_only_total_on(date)
      MediaAttachment.each_for_account(remote_account.id).sum do |media|
        date.all_day.cover?(media.created_at) ? stored_bytes(media) : 0
      end
    end
  end
end
