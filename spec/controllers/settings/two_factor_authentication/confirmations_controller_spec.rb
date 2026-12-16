# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Settings::TwoFactorAuthentication::ConfirmationsController do
  render_views

  shared_examples 'renders expected page' do
    it 'renders the new view with QR code' do
      subject

      expect(response).to have_http_status(200)
      expect(response.body)
        .to include(qr_code_markup)
      expect(response.parsed_body)
        .to have_title(I18n.t('settings.two_factor_authentication'))
    end

    def qr_code_markup
      RQRCode::QRCode
        .new(totp_provisioning_uri)
        .as_svg(padding: 0, module_size: 4, use_path: true)
    end

    def totp_provisioning_uri
      ROTP::TOTP
        .new(otp_secret_value, issuer: Rails.configuration.x.local_domain)
        .provisioning_uri(user.email)
    end
  end

  [true, false].each do |with_otp_secret|
    let(:user) { Fabricate(:user, email: 'local-part@domain', otp_secret: with_otp_secret ? 'oldotpsecret' : nil) }

    let(:otp_secret_value) { 'thisisasecretforthespecofnewview' }

    context 'when signed in' do
      before { sign_in user, scope: :user }

      describe 'GET #new' do
        context 'when a new otp secret has been set in the session' do
          subject do
            get :new, session: { challenge_passed_at: Time.now.utc, new_otp_secret: otp_secret_value }
          end

          it_behaves_like 'renders expected page'
        end

        it 'redirects if a new otp_secret has not been set in the session' do
          get :new, session: { challenge_passed_at: Time.now.utc }

          expect(response).to redirect_to('/settings/otp_authentication')
        end
      end

      describe 'POST #create' do
        describe 'when form_two_factor_confirmation parameter is not provided' do
          it 'raises ActionController::ParameterMissing' do
            post :create, params: {}, session: { challenge_passed_at: Time.now.utc, new_otp_secret: otp_secret_value }

            expect(response).to have_http_status(400)
          end
        end

        describe 'when creation succeeds' do
          context 'when user has already generated backup codes' do
            before do
              user.generate_otp_backup_codes!
              user.save!
              prepare_user_otp_consumption_response(true)
              allow(controller).to receive(:current_user).and_return(user)
            end

            it 'does not regenerate backup codes and redirects' do
              stored_codes = user.otp_backup_codes

              expect { post_create_with_options }
                .to change { user.reload.otp_secret }.to otp_secret_value

              expect(user.otp_backup_codes).to eq(stored_codes)
              expect(flash[:notice])
                .to eq(I18n.t('two_factor_authentication.enabled_success'))
              expect(response)
                .to have_http_status(302)
              expect(response)
                .to redirect_to settings_two_factor_authentication_methods_path
            end
          end

          context 'when user has not generated backup codes yet' do
            before do
              prepare_user_otp_consumption_response(true)
              allow(controller).to receive(:current_user).and_return(user)
            end

            it 'renders page with success' do
              expect { post_create_with_options }
                .to change { user.reload.otp_secret }.to otp_secret_value

              expect(flash[:notice])
                .to eq(I18n.t('two_factor_authentication.enabled_success'))
              expect(response)
                .to have_http_status(200)
              displayed_codes = response.parsed_body.css('ol.recovery-codes samp').map(&:text)
              expect(displayed_codes.size).to eq(user.class.otp_number_of_backup_codes)
              expect(displayed_codes.zip(user.otp_backup_codes)).to all(satisfy do |code, stored_hash|
                Devise::Encryptor.compare(user.class, stored_hash, code)
              end)
              expect(response.parsed_body)
                .to have_title(I18n.t('settings.two_factor_authentication'))
            end
          end
        end

        describe 'when creation fails' do
          subject do
            expect { post_create_with_options }
              .to(not_change { user.reload.otp_secret })
          end

          before do
            prepare_user_otp_consumption_response(false)
            allow(controller).to receive(:current_user).and_return(user)
          end

          it 'renders page with error message' do
            subject

            expect(response.parsed_body)
              .to have_css('.flash-message', text: I18n.t('otp_authentication.wrong_code'))
          end

          it_behaves_like 'renders expected page'
        end

        private

        def post_create_with_options
          post :create,
               params: { form_two_factor_confirmation: { otp_attempt: '123456' } },
               session: { challenge_passed_at: Time.now.utc, new_otp_secret: otp_secret_value }
        end

        def prepare_user_otp_consumption_response(result)
          options = { otp_secret: otp_secret_value }
          allow(user)
            .to receive(:validate_and_consume_otp!)
            .with('123456', options)
            .and_return(result)
        end
      end
    end
  end
end
