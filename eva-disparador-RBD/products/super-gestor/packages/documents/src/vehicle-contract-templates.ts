// Modelos HTML dos contratos de veículo (`templates/contracts/`), importados
// como texto. Exige um bundler que entenda `?raw` (Vite/Vitest); no Node puro,
// leia os arquivos com `fs`.
import vehicleRentalTemplate from "../../../templates/contracts/vehicle-rental-ride-hailing.html?raw";
import vehicleSaleTemplate from "../../../templates/contracts/vehicle-sale-installment.html?raw";

export { vehicleRentalTemplate, vehicleSaleTemplate };
