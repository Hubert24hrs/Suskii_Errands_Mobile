'use client';

import type { Dictionary } from '@/lib/i18n/en';
import { BUSINESS_TYPES, type BusinessPurpose, type BusinessType, type RegisterBusinessInput } from '@/mocks/types';

/** The company details register_business takes, as the form holds them. */
export interface BusinessFieldValues {
  legalName: string;
  registrationNumber: string;
  businessType: BusinessType | '';
  taxId: string;
  addressLine: string;
  city: string;
  stateRegion: string;
  contactEmail: string;
  contactPhone: string;
}

export const emptyBusinessFields: BusinessFieldValues = {
  legalName: '',
  registrationNumber: '',
  businessType: '',
  taxId: '',
  addressLine: '',
  city: '',
  stateRegion: '',
  contactEmail: '',
  contactPhone: '',
};

/** Everything but the tax ID is asked for; the server checks the formats. */
export function businessFieldsComplete(v: BusinessFieldValues): boolean {
  return (
    v.legalName.trim().length >= 2 &&
    v.registrationNumber.trim().length >= 3 &&
    v.businessType !== '' &&
    v.addressLine.trim() !== '' &&
    v.city.trim() !== '' &&
    v.stateRegion.trim() !== '' &&
    v.contactEmail.trim() !== '' &&
    v.contactPhone.trim() !== ''
  );
}

export function toRegisterBusinessInput(v: BusinessFieldValues, purpose: BusinessPurpose): RegisterBusinessInput {
  return {
    purpose,
    legalName: v.legalName.trim(),
    registrationNumber: v.registrationNumber.trim(),
    businessType: v.businessType as BusinessType,
    taxId: v.taxId.trim() || undefined,
    addressLine: v.addressLine.trim(),
    city: v.city.trim(),
    stateRegion: v.stateRegion.trim(),
    contactEmail: v.contactEmail.trim(),
    contactPhone: v.contactPhone.trim(),
  };
}

export function BusinessFields({
  dict,
  value,
  onChange,
  inputClassName,
  labelClassName,
  idPrefix,
}: {
  dict: Dictionary;
  value: BusinessFieldValues;
  onChange: (next: BusinessFieldValues) => void;
  inputClassName: string;
  labelClassName: string;
  idPrefix: string;
}) {
  const t = dict.businessForm;
  const set = <K extends keyof BusinessFieldValues>(key: K, v: BusinessFieldValues[K]) => onChange({ ...value, [key]: v });
  const text = (
    key: Exclude<keyof BusinessFieldValues, 'businessType'>,
    label: string,
    options: { type?: string; maxLength: number; autoComplete?: string; wide?: boolean },
  ) => (
    <label className={`flex flex-col gap-xs ${options.wide ? 'sm:col-span-2' : ''}`}>
      <span className={labelClassName}>{label}</span>
      <input
        data-testid={`${idPrefix}-${key}`}
        type={options.type ?? 'text'}
        value={value[key]}
        maxLength={options.maxLength}
        autoComplete={options.autoComplete}
        onChange={(e) => set(key, e.target.value)}
        className={inputClassName}
      />
    </label>
  );

  return (
    <div className="grid gap-md sm:grid-cols-2">
      {text('legalName', t.legalName, { maxLength: 160, autoComplete: 'organization', wide: true })}
      {text('registrationNumber', t.registrationNumber, { maxLength: 40 })}
      <label className="flex flex-col gap-xs">
        <span className={labelClassName}>{t.businessType}</span>
        <select
          data-testid={`${idPrefix}-businessType`}
          value={value.businessType}
          onChange={(e) => set('businessType', e.target.value as BusinessType | '')}
          className={inputClassName}
        >
          <option value="" disabled>
            {t.businessTypeHint}
          </option>
          {BUSINESS_TYPES.map((type) => (
            <option key={type} value={type}>
              {t.types[type]}
            </option>
          ))}
        </select>
      </label>
      {text('taxId', t.taxId, { maxLength: 40 })}
      {text('addressLine', t.address, { maxLength: 200, autoComplete: 'street-address', wide: true })}
      {text('city', t.city, { maxLength: 80, autoComplete: 'address-level2' })}
      {text('stateRegion', t.stateRegion, { maxLength: 80, autoComplete: 'address-level1' })}
      {text('contactEmail', t.email, { type: 'email', maxLength: 254, autoComplete: 'email' })}
      {text('contactPhone', t.phone, { type: 'tel', maxLength: 20, autoComplete: 'tel' })}
      <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary sm:col-span-2">{t.sealedNote}</p>
    </div>
  );
}
