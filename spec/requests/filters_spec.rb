# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Filters' do
  describe 'GET /filters' do
    it 'shows owned filter counts and a bounded keyword preview without loading rules', :aggregate_failures do
      user = Fabricate(:user)
      sign_in user
      repository = FilterRepository.new(user.account)
      filter = Fabricate(:custom_filter, account: user.account, phrase: 'Visible filter', expires_at: 1.hour.ago)
      Fabricate(:custom_filter, phrase: 'Unrelated filter')
      %w(First Second Third Fourth Fifth Sixth).each { |word| repository.create_keyword!(filter.id, keyword: word) }
      repository.create_status_rule!(filter.id, status_id: Fabricate(:status).id)

      events = capture_notifications('sql.qsql') { get filters_path }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Visible filter', 'First, Second, Third, Fourth, Fifth, …',
                                       I18n.t('filters.index.keywords', count: 6), I18n.t('filters.index.statuses', count: 1),
                                       I18n.t('invites.expired'))
      expect(response.body).not_to include('Unrelated filter', 'Sixth')
      labels = events.map { |event| event.payload[:label] }
      expect(labels.grep(/\A(?:Filters::Queries|FilterQueries)::/)).to eq(['Filters::Queries::SettingsSummaries'])
    end

    context 'with signed out user' do
      it 'redirects to sign in page' do
        get filters_path

        expect(response)
          .to redirect_to(new_user_session_path)
      end
    end
  end

  describe 'POST /filters' do
    before { sign_in Fabricate :user }

    it 'gracefully handles invalid nested params' do
      post filters_path(custom_filter: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end

  describe 'PUT /filters/:id' do
    before { sign_in(user) }

    let(:user) { Fabricate(:user) }
    let(:filter) { Fabricate(:custom_filter, account: user.account) }

    it 'gracefully handles invalid nested params' do
      put filter_path(filter, custom_filter: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end
