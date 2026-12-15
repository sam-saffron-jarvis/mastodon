# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings / Exports' do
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

  describe 'GET /settings/application/:id' do
    context 'when user does not own application' do
      let(:application) { Fabricate :application }

      it 'returns http missing' do
        get settings_application_path(application)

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

  describe 'PUT /settings/applications/:id' do
    let(:application) { Fabricate :application, owner: user }

    it 'gracefully handles invalid nested params' do
      put settings_application_path(application.id, doorkeeper_application: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end
