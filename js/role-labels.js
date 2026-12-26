// Building-type-aware display names for a building_members.role value. The role
// stored in the database never changes by building type (RLS/permissions only
// care about 'admin'/'committee'/'guard'/'vendor'/'landlord'/'tenant'/'staff') —
// this only changes what a human sees, e.g. a commercial building's 'staff'
// reads as "Reception" instead of "Staff".
const LABELS = {
    residential: { admin: "Admin", committee: "Committee", guard: "Guard", vendor: "Vendor", landlord: "Owner", tenant: "Tenant", staff: "Staff" },
    commercial: { admin: "Admin", committee: "Committee", guard: "Guard", vendor: "Vendor", landlord: "Owner", tenant: "Tenant", staff: "Reception" },
    mixed: { admin: "Admin", committee: "Committee", guard: "Guard", vendor: "Vendor", landlord: "Owner", tenant: "Tenant", staff: "Staff / Reception" }
};

export function roleLabel(role, buildingType) {
    return LABELS[buildingType]?.[role] ?? LABELS.residential[role] ?? role;
}
