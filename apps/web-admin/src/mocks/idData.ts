// The IDs of the demo, kept the way the server keeps them: two steps for each person, and what is
// on file beside the number. Seven people, one for each way an ID can lie on an officer's desk.

import type { IdDetails, IdHalfName, KycStepStatus } from './types';

/** One row of `kyc.kyc_steps`. Times are texts with microseconds, as the server writes them. */
export interface MockKycStep {
  id: string;
  status: KycStepStatus;
  reasonKey?: string;
  submittedAt: string;
  reviewedAt?: string;
  reviewerId?: string;
  attempts: number;
  uploadRefs: string[];
}

export interface MockId {
  personId: string;
  personName: string;
  country: string;
  number?: MockKycStep;
  photo?: MockKycStep;
  /** The row of `kyc.identity_documents`. A refused number takes it along. */
  onFile?: IdDetails & { onAnotherAccount: boolean };
}

let moments = 0;

/** A time as the server writes it: to the microsecond, which no Date can hold. */
export function serverTime(at: Date): string {
  moments = (moments % 999) + 1;
  return `${at.toISOString().slice(0, 23)}${String(moments).padStart(3, '0')}+00:00`;
}

const OFFICER = 'admin-femi';

export function mockIds(hoursAgo: (n: number) => Date): MockId[] {
  const waiting = (id: string, hours: number, attempts = 1): MockKycStep => ({
    id,
    status: 'in_review',
    submittedAt: serverTime(hoursAgo(hours)),
    attempts,
    uploadRefs: [],
  });
  const decided = (
    id: string,
    hours: number,
    status: 'verified' | 'rejected',
    reasonKey?: string,
  ): MockKycStep => ({
    ...waiting(id, hours + 5),
    status,
    reasonKey,
    reviewedAt: serverTime(hoursAgo(hours)),
    reviewerId: OFFICER,
  });
  const photo = (step: MockKycStep, ref: string): MockKycStep => ({ ...step, uploadRefs: [ref] });

  return [
    // Both halves wait. Nobody asked this person for a name or a birth date.
    {
      personId: 'mu-5', personName: 'Ngozi Bello', country: 'NG',
      number: waiting('ks-1', 3, 2),
      photo: photo(waiting('ks-2', 3, 2), 'mu-5/id.jpg'),
      onFile: {
        idType: 'nin', idNumber: '12345678901', issuingCountry: 'NG', issuingCountryGiven: false,
        onAnotherAccount: false,
      },
    },
    // A number, and no photo since.
    {
      personId: 'mu-2', personName: 'Chidi Eze', country: 'NG',
      number: waiting('ks-3', 96),
      onFile: {
        idType: 'nin', idNumber: '23456789012', issuingCountry: 'NG', issuingCountryGiven: false,
        onAnotherAccount: false,
      },
    },
    // A passport from another country, whose number is on file for a second account as well.
    {
      personId: 'mp-5', personName: 'Otieno Ouma', country: 'KE',
      number: waiting('ks-4', 7),
      photo: photo(waiting('ks-5', 7), 'mp-5/passport.jpg'),
      onFile: {
        idType: 'passport', idNumber: 'B0I1O0234', issuingCountry: 'UG', issuingCountryGiven: true,
        firstName: 'Otieno', lastName: 'Ouma', dateOfBirth: '1992-03-04', onAnotherAccount: true,
      },
    },
    // The number is approved already, and only the photo waits. Sent before anybody was asked which
    // country had issued it.
    {
      personId: 'mp-3', personName: 'Yaw Darko', country: 'GH',
      number: decided('ks-6', 30, 'verified'),
      photo: photo(waiting('ks-7', 20, 2), 'mp-3/licence.jpg'),
      onFile: {
        idType: 'drivers_licence', idNumber: 'DRK0091873', issuingCountry: 'GH',
        issuingCountryGiven: false, onAnotherAccount: false,
      },
    },
    // The photo was refused, so the number waits for a new one.
    {
      personId: 'mu-8', personName: 'Efua Boateng', country: 'GH',
      number: waiting('ks-8', 50),
      photo: photo(decided('ks-9', 26, 'rejected', 'kycRejectDocUnreadable'), 'mu-8/card.jpg'),
      onFile: {
        idType: 'ghana_card', idNumber: 'GHA7120034459', issuingCountry: 'GH',
        issuingCountryGiven: false, onAnotherAccount: false,
      },
    },
    // Approved whole.
    {
      personId: 'mp-1', personName: 'Emeka Obi', country: 'NG',
      number: decided('ks-10', 290, 'verified'),
      photo: photo(decided('ks-11', 289, 'verified'), 'mp-1/licence.jpg'),
      onFile: {
        idType: 'drivers_licence', idNumber: 'LAG83920AA11', issuingCountry: 'NG',
        issuingCountryGiven: true, firstName: 'Emeka', lastName: 'Obi', dateOfBirth: '1988-11-23',
        onAnotherAccount: false,
      },
    },
    // Approved long ago, and suspended as a provider since. Only a super admin takes the number back.
    {
      personId: 'mp-4', personName: 'Blessing Adeyemi', country: 'NG',
      number: decided('ks-12', 200 * 24, 'verified'),
      photo: photo(decided('ks-13', 200 * 24 - 1, 'verified'), 'mp-4/licence.jpg'),
      onFile: {
        idType: 'drivers_licence', idNumber: 'ABJ41772CC08', issuingCountry: 'NG',
        issuingCountryGiven: false, onAnotherAccount: false,
      },
    },
  ];
}

export const STEP_KIND_OF_HALF: Readonly<Record<IdHalfName, string>> = {
  number: 'government_id',
  photo: 'id_document_capture',
};
