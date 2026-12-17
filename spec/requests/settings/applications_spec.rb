# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings / Applications' do
  let(:user) { Fabricate :user }

  before { sign_in user }

  it 'lists only owned applications, newest first' do
    older = Fabricate(:application, owner: user)
    newer = Fabricate(:application, owner: user)
    Fabricate(:application, owner: Fabricate(:user))

    get settings_applications_path

    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).css('tbody tr td:first-child a').pluck('href'))
      .to eq([settings_application_path(newer), settings_application_path(older)])
  end

  describe 'GET /settings/applications/:id' do
    it 'issues a token on first view and shows the same token on subsequent views', :aggregate_failures do
      application = Fabricate(:application, owner: user)

      expect { get settings_application_path(application) }
        .to change { OAuthTokenCounts.for_application(user.id, application.id) }.from(0).to(1)
      token = Doorkeeper::AccessToken.for_owner(application_id: application.id, resource_owner_id: user.id)
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).css('code').map(&:text)).to include(token.token)

      Fabricate(:access_token, application:, resource_owner_id: user.id)
      events = capture_notifications('sql.qsql') do
        expect { get settings_application_path(application) }
          .not_to change { OAuthTokenCounts.for_application(user.id, application.id) }
      end
      expect(Nokogiri::HTML(response.body).css('code').map(&:text)).to include(token.token)
      labels = events.map { |event| event.payload[:label] }
      expect(labels).to include('UserSecurity::DeveloperAppToken::Queries::FirstToken')
      expect(labels).not_to include('DoorkeeperQueries::AccessTokenQueries::FirstForOwner')
    end

    context 'when user does not own application' do
      let(:application) { Fabricate :application }

      it 'returns http missing' do
        expect { get settings_application_path(application) }
          .not_to change { OAuthTokenCounts.for_application(user.id, application.id) }

        expect(response)
          .to have_http_status(404)
      end
    end
  end

  describe 'POST /settings/applications' do
    subject { post '/settings/applications', params: params }

    let(:params) do
      {
        doorkeeper_application: {
          name: 'My New App',
          redirect_uri: 'urn:ietf:wg:oauth:2.0:oob',
          website: 'http://google.com',
          scopes: 'read write follow',
        },
      }
    end

    it 'supports passing scope values as string' do
      expect { subject }
        .to change(Doorkeeper::Application, :count).by(1)
      expect(response)
        .to redirect_to(settings_applications_path)
      expect(Doorkeeper::Application.owned_page(user.id, page: 1).map(&:name)).to eq(['My New App'])
    end

    it 'gracefully handles invalid nested params' do
      post settings_applications_path(doorkeeper_application: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end

  describe 'POST /settings/applications/:id/regenerate' do
    it 'replaces only the developer token when the details page is next viewed', :aggregate_failures do
      application = Fabricate(:application, owner: user)
      token = Fabricate(:access_token, application: application, resource_owner_id: user.id)
      other_token = Fabricate(:access_token, application: application, resource_owner_id: Fabricate(:user).id)

      post regenerate_settings_application_path(application)

      expect(response).to redirect_to(settings_application_path(application))
      expect(Doorkeeper::AccessToken.find_by(id: token.id)).to be_nil
      expect(Doorkeeper::AccessToken.find_by(id: other_token.id)).to eq(other_token)
      expect(OAuthTokenCounts.for_application(user.id, application.id)).to eq(0)

      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(OAuthTokenCounts.for_application(user.id, application.id)).to eq(1)
    end
  end

  describe 'PUT /settings/applications/:id' do
    let(:application) { Fabricate :application, owner: user }

    it 'shows the token when an invalid update re-renders the details page', :aggregate_failures do
      expect { put settings_application_path(application), params: { doorkeeper_application: { name: '' } } }
        .to change { OAuthTokenCounts.for_application(user.id, application.id) }.from(0).to(1)

      token = Doorkeeper::AccessToken.for_owner(application_id: application.id, resource_owner_id: user.id)
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).css('code').map(&:text)).to include(token.token)
    end

    it 'gracefully handles invalid nested params' do
      put settings_application_path(application.id, doorkeeper_application: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end
