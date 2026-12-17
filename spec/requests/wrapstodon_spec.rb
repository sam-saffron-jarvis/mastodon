# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Wrapstodon' do
  let(:generated_annual_report) { AnnualReport.new(user.account, Time.current.year).generate }
  let(:user) { Fabricate :user }

  describe 'GET /@:account_username/wrapstodon/:year/:share_key' do
    it 'shows the valid shared report but not currently private post content', :aggregate_failures do
      public_post = Fabricate(:status, account: user.account, text: 'Public annual story')
      private_post = Fabricate(:status, account: user.account, visibility: :private, text: 'Private annual story')
      report = GeneratedAnnualReport.create(account_id: user.account_id, year: 2025, schema_version: 2, share_key: 'owned-share-key',
                                            data: { top_statuses: { by_reblogs: public_post.id.to_s, by_replies: private_post.id.to_s } })

      get public_wrapstodon_path(account_username: user.account.username, year: report.year, share_key: report.share_key)

      expect(response).to have_http_status(:ok)
      payload = JSON.parse(Nokogiri::HTML(response.body).at_css('#wrapstodon-data').text)
      expect(payload.fetch('statuses').pluck('id')).to eq([public_post.id.to_s])
      expect(response.body).not_to include('Private annual story')
    end

    it 'requires a matching owner, year, and share key', :aggregate_failures do
      report = generated_annual_report
      other = Fabricate(:user)
      Fabricate(:generated_annual_report, account: other.account, year: report.year, share_key: 'different-key')

      get public_wrapstodon_path(account_username: other.account.username, year: report.year, share_key: report.share_key)
      expect(response).to have_http_status(:not_found)

      get public_wrapstodon_path(account_username: user.account.username, year: report.year + 1, share_key: report.share_key)
      expect(response).to have_http_status(:not_found)

      get public_wrapstodon_path(account_username: user.account.username, year: 2**31, share_key: report.share_key)
      expect(response).to have_http_status(:not_found)
    end

    context 'when share_key is invalid' do
      it 'returns not found' do
        get public_wrapstodon_path(account_username: user.account.username, year: generated_annual_report.year, share_key: 'sharks')

        expect(response)
          .to have_http_status(404)
      end
    end
  end
end
